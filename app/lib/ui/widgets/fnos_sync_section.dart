import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/cloud_sync_coordinator.dart';
import '../../core/desktop_nav.dart';
import '../../core/engine_client.dart';
import '../../core/library_store.dart';
import '../responsive.dart';
import '../screens/cloud_sync_detail_screen.dart';

/// Per-app-launch guards shared by the startup sync/login coordinator and the
/// Settings card so opening Settings never stacks a second login dialog or a
/// duplicate startup sync on top of the launch one.
class CloudSyncSession {
  CloudSyncSession._();

  static bool loginPromptedThisLaunch = false;
  static bool startupSyncAttempted = false;

  @visibleForTesting
  static void resetForTest() {
    loginPromptedThisLaunch = false;
    startupSyncAttempted = false;
    CloudSyncCoordinator.instance.resetForTest();
  }
}

/// Opens the cloud sync login dialog (account and password only) and marks this
/// launch as having shown the automatic login prompt.
Future<bool?> showCloudSyncLoginDialog(BuildContext context,
    {bool barrierDismissible = true}) {
  CloudSyncSession.loginPromptedThisLaunch = true;
  return showDialog<bool>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (_) => const _FnosLoginDialog(),
  );
}

/// Shared edit dialog for both the settings summary card and the detail page.
Future<bool?> showSyncEditDialog(BuildContext context, Map<String, dynamic> cfg) {
  return showDialog<bool>(
    context: context,
    builder: (_) => _FnosEditDialog(
      initialUsername: (cfg['username'] ?? '').toString(),
      initialUrl: (cfg['url'] ?? '').toString(),
      initialFolder: (cfg['folder'] ?? 'MusicFlow').toString(),
    ),
  );
}

/// Compact cloud-sync summary card used in Settings.
///
/// Shows live status icon/colour, account, playlist/liked counts and exact last
/// sync time, plus auto-sync switch, edit and logout. Tapping the
/// card body opens the dedicated [CloudSyncDetailScreen].
class FnosSyncSection extends StatefulWidget {
  const FnosSyncSection({super.key});

  @override
  State<FnosSyncSection> createState() => _FnosSyncSectionState();
}

class _FnosSyncSectionState extends State<FnosSyncSection> {
  Map<String, dynamic>? _cfg;
  bool _loadFailed = false;
  bool _busy = false;
  bool _loginDialogOpen = false;
  bool _autoPrompted = false;
  bool _autoRanOnce = false;
  final CloudSyncCoordinator _coord = CloudSyncCoordinator.instance;
  int _lastCoordVersion = 0;

  bool get _isBusy => _busy || _coord.autoRunning;

  @override
  void initState() {
    super.initState();
    _lastCoordVersion = _coord.resultVersion;
    _coord.addListener(_onCoordChange);
    _load();
  }

  @override
  void dispose() {
    _coord.removeListener(_onCoordChange);
    super.dispose();
  }

  void _onCoordChange() {
    if (!mounted) return;
    final changed = _coord.resultVersion != _lastCoordVersion;
    if (changed) _lastCoordVersion = _coord.resultVersion;
    setState(() {});
    if (changed && _cfg?['loggedIn'] == true) {
      unawaited(_reloadQuietly());
    }
  }

  Future<void> _runOpenSync() async {
    await _coord.syncOnOpen();
    await _reloadQuietly();
  }

  Future<void> _load() async {
    final engine = context.read<EngineClient>();
    try {
      final cfg = await engine.syncConfig();
      if (!mounted) return;
      setState(() {
        _cfg = cfg;
        _loadFailed = false;
      });
      _coord.attach(engine: engine, library: _libraryOrNull());
      if (cfg['loggedIn'] != true) {
        if (!_autoPrompted && !CloudSyncSession.loginPromptedThisLaunch) {
          _autoPrompted = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _cfg?['loggedIn'] != true && !_loginDialogOpen) {
              _openLoginDialog();
            }
          });
        }
      } else if (cfg['autoSync'] != false && !_autoRanOnce) {
        _autoRanOnce = true;
        if (!CloudSyncSession.startupSyncAttempted) {
          CloudSyncSession.startupSyncAttempted = true;
          unawaited(_runOpenSync());
        }
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _cfg = null;
        _loadFailed = true;
      });
    }
  }

  LibraryStore? _libraryOrNull() {
    try {
      return context.read<LibraryStore>();
    } catch (_) {
      return null;
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
    ));
  }

  Future<void> _openLoginDialog() async {
    if (!mounted || _loginDialogOpen) return;
    _loginDialogOpen = true;
    final ok = await showCloudSyncLoginDialog(context);
    _loginDialogOpen = false;
    if (ok == true && mounted) {
      CloudSyncSession.startupSyncAttempted = true;
      _coord.markOpenSyncDone();
      await _reloadQuietly();
      if (mounted) await _runSync();
    }
  }

  void _openDetail() {
    if (!mounted) return;
    if (isDesktopLayout(context)) {
      try {
        context.read<DesktopNav>().open(
            const PaneEntry(kind: PaneKind.cloudSync, title: '云同步'));
        return;
      } catch (_) {}
    }
    Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const CloudSyncDetailScreen()));
  }

  Future<void> _reloadQuietly() async {
    try {
      final cfg = await context.read<EngineClient>().syncConfig();
      if (mounted) setState(() => _cfg = cfg);
    } catch (_) {}
  }

  Future<void> _runSync({bool silent = false}) async {
    if (!mounted || _busy) return;
    final engine = context.read<EngineClient>();
    final libStore = _libraryOrNull();
    setState(() => _busy = true);
    try {
      final r = await engine.runSync();
      _coord.noteExternalSyncCompleted();
      Map<String, dynamic>? fresh;
      try {
        fresh = await engine.syncConfig();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        if (fresh != null) {
          _cfg = {...fresh, ...r};
        } else if (_cfg != null) {
          _cfg = <String, dynamic>{..._cfg!, ...r};
        }
      });
      if (r['ok'] == true) {
        try {
          await libStore?.refresh(silent: true);
        } catch (_) {}
        if (!mounted || silent) return;
        final msg = (r['message'] as String?) ?? '同步完成';
        _toast(msg.isEmpty ? '同步完成' : msg);
      } else if (!silent) {
        _toast((r['error'] as String?) ?? '同步失败，请重试');
      }
    } catch (e) {
      if (!silent) _toast('同步失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleAutoSync(bool v) async {
    setState(() => _busy = true);
    try {
      final r = await context.read<EngineClient>().saveSyncConfig(autoSync: v);
      if (!mounted) return;
      if (r['ok'] == true) {
        setState(() => _cfg = {...?_cfg, ...r});
      } else {
        _toast((r['error'] as String?) ?? '设置失败');
      }
    } catch (e) {
      _toast('设置失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openEditDialog() async {
    final cfg = _cfg;
    if (cfg == null || _busy) return;
    final saved = await showSyncEditDialog(context, cfg);
    if (saved == true && mounted) {
      await _reloadQuietly();
      if (mounted) _toast('同步设置已保存');
    }
  }

  Future<void> _confirmLogout() async {
    if (_busy) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出云同步？', style: TextStyle(fontSize: 16)),
        content: const Text(
          '将清除本机保存的账户和密码；本机歌单与已同步到云端的文件都不会被删除。\n下次打开应用或进入系统设置时会再次提示登录。',
          style: TextStyle(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('sync_logout_confirm'),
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
        setState(() => _cfg = r);
        _toast('已退出云同步');
      } else {
        _toast((r['error'] as String?) ?? '退出登录失败');
      }
    } catch (e) {
      _toast('退出登录失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _statusLine() {
    final lastError = (_cfg?['lastError'] ?? '').toString();
    if (lastError.isNotEmpty) return lastError;
    final at = (_cfg?['lastSyncAt'] as num?)?.toInt() ?? 0;
    if (at <= 0) return '尚未同步过 · 同步歌单与喜欢';
    final now = DateTime.now();
    final dt = DateTime.fromMillisecondsSinceEpoch(at);
    String two(int n) => n.toString().padLeft(2, '0');
    final diff = now.difference(dt).inSeconds.abs();
    final clock = '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
    return diff <= 8 ? '上次同步：刚刚（$clock）' : '上次同步：$clock';
  }

  Widget _statusIcon(ColorScheme scheme) {
    final lastError = (_cfg?['lastError'] ?? '').toString();
    final running =
        _isBusy || _cfg?['running'] == true || _cfg?['syncing'] == true;
    if (running) {
      return SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(strokeWidth: 2.2, color: scheme.primary),
      );
    }
    if (lastError.isNotEmpty) {
      return const Icon(Icons.cloud_off_rounded, size: 22, color: Color(0xFFE5484D));
    }
    return Icon(Icons.cloud_done_rounded, size: 22, color: scheme.primary);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final secondary = scheme.onSurface.withValues(alpha: 0.62);
    final lib = _libraryOrNull();

    Widget body;
    if (_cfg == null && !_loadFailed) {
      body = ListTile(
        leading: Icon(Icons.cloud_sync_outlined, size: 22, color: secondary),
        title: const Text('云同步', style: TextStyle(fontSize: 14.5)),
        subtitle: Text('正在读取同步状态…',
            style: TextStyle(fontSize: 12, color: secondary)),
      );
    } else if (_loadFailed) {
      body = ListTile(
        leading: Icon(Icons.cloud_off_outlined, size: 22, color: secondary),
        title: const Text('云同步', style: TextStyle(fontSize: 14.5)),
        subtitle: Text('同步服务暂未响应，点击重试',
            style: TextStyle(fontSize: 12, color: secondary)),
        trailing: const Icon(Icons.refresh_rounded, size: 20),
        onTap: _load,
      );
    } else if (_cfg!['loggedIn'] != true) {
      body = ListTile(
        leading: Icon(Icons.cloud_sync_outlined, size: 22, color: secondary),
        title: const Text('云同步', style: TextStyle(fontSize: 14.5)),
        subtitle: Text('未登录 · 登录后同步歌单与喜欢',
            style: TextStyle(fontSize: 12, color: secondary)),
        trailing: FilledButton.tonal(
          key: const Key('sync_login_entry'),
          onPressed: _openLoginDialog,
          style: FilledButton.styleFrom(
            minimumSize: const Size(64, 36),
            padding: const EdgeInsets.symmetric(horizontal: 16),
          ),
          child: const Text('登录', style: TextStyle(fontSize: 13)),
        ),
        onTap: _openDetail,
      );
    } else {
      final lastError = (_cfg!['lastError'] ?? '').toString();
      final countText = lib != null
          ? '歌单 ${lib.playlists.length} · 喜欢 ${lib.liked.length} · '
          : '';
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            leading: _statusIcon(scheme),
            title: Text('云同步 · ${_cfg!['username']}',
                style: const TextStyle(fontSize: 14.5),
                overflow: TextOverflow.ellipsis),
            subtitle: Text('$countText${_statusLine()}',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.4,
                  color: lastError.isNotEmpty
                      ? const Color(0xFFE5484D)
                      : secondary,
                )),
            trailing: IconButton(
              key: const Key('sync_edit_entry'),
              tooltip: '编辑同步设置',
              onPressed: _busy ? null : _openEditDialog,
              icon: const Icon(Icons.edit_outlined, size: 20),
            ),
            onTap: _openDetail,
          ),
          SwitchListTile(
            key: const Key('sync_auto_switch'),
            dense: true,
            value: _cfg!['autoSync'] != false,
            onChanged: _isBusy ? null : _toggleAutoSync,
            title: const Text('自动同步', style: TextStyle(fontSize: 13.5)),
            subtitle: Text('打开、退出与每 3 分钟自动同步',
                style: TextStyle(fontSize: 11.5, color: secondary)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _isBusy
                        ? '正在自动同步…'
                        : (_cfg!['autoSync'] != false ? '自动同步已开启' : '自动同步已关闭'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: secondary),
                  ),
                ),
                TextButton(
                  key: const Key('sync_logout_button'),
                  onPressed: _isBusy ? null : _confirmLogout,
                  child: const Text('退出登录',
                      style: TextStyle(fontSize: 13, color: Color(0xFFE5484D))),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Card(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.42),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.onSurface.withValues(alpha: 0.07)),
        ),
        clipBehavior: Clip.antiAlias,
        child: body,
      ),
    );
  }
}

/// Login dialog: strictly two text fields — account and password. Never shows
/// a brand name, server host or any address hint.
class _FnosLoginDialog extends StatefulWidget {
  const _FnosLoginDialog();

  @override
  State<_FnosLoginDialog> createState() => _FnosLoginDialogState();
}

class _FnosLoginDialogState extends State<_FnosLoginDialog> {
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  bool _showPass = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final u = _userCtrl.text.trim();
    final p = _passCtrl.text;
    if (u.isEmpty || p.isEmpty) {
      setState(() => _error = '请输入账户和密码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await context
          .read<EngineClient>()
          .loginSync(username: u, password: p);
      if (!mounted) return;
      if (r['ok'] == true) {
        Navigator.of(context).pop(true);
        return;
      }
      setState(() {
        _busy = false;
        _error = (r['error'] as String?) ?? '登录失败，请检查账户和密码';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e is EngineException ? e.message : '无法连接同步服务，请重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      titlePadding: const EdgeInsets.fromLTRB(24, 22, 24, 6),
      contentPadding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
      actionsPadding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
      title: const Text('云同步登录', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '登录后同步歌单与喜欢',
                style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: Theme.of(context)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.58)),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const Key('sync_login_username'),
                controller: _userCtrl,
                autofocus: true,
                enabled: !_busy,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: '账户',
                  hintText: '请输入账户',
                  prefixIcon: Icon(Icons.person_outline_rounded),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('sync_login_password'),
                controller: _passCtrl,
                obscureText: !_showPass,
                enabled: !_busy,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: '密码',
                  hintText: '请输入密码',
                  prefixIcon: const Icon(Icons.lock_outline_rounded),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  suffixIcon: IconButton(
                    tooltip: _showPass ? '隐藏密码' : '显示密码',
                    onPressed: () =>
                        setState(() => _showPass = !_showPass),
                    icon: Icon(_showPass
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined),
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE5484D).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                        color: const Color(0xFFE5484D).withValues(alpha: 0.3)),
                  ),
                  child: Text(_error!,
                      key: const Key('sync_login_error'),
                      style: const TextStyle(
                          fontSize: 12.5,
                          color: Color(0xFFE5484D),
                          height: 1.4)),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('sync_login_cancel'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('sync_login_submit'),
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? '登录中…' : '登录',
              style: const TextStyle(fontSize: 14)),
        ),
      ],
    );
  }
}

/// Edit dialog for already-logged-in settings. Password stays blank unless
/// changed; server URL and folder live in a collapsible advanced section.
class _FnosEditDialog extends StatefulWidget {
  const _FnosEditDialog({
    required this.initialUsername,
    required this.initialUrl,
    required this.initialFolder,
  });

  final String initialUsername;
  final String initialUrl;
  final String initialFolder;

  @override
  State<_FnosEditDialog> createState() => _FnosEditDialogState();
}

class _FnosEditDialogState extends State<_FnosEditDialog> {
  late final TextEditingController _userCtrl =
      TextEditingController(text: widget.initialUsername);
  final _passCtrl = TextEditingController();
  late final TextEditingController _urlCtrl =
      TextEditingController(text: widget.initialUrl);
  late final TextEditingController _folderCtrl =
      TextEditingController(text: widget.initialFolder);

  bool _showPass = false;
  bool _showAdvanced = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _userCtrl.dispose();
    _passCtrl.dispose();
    _urlCtrl.dispose();
    _folderCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final u = _userCtrl.text.trim();
    final p = _passCtrl.text;
    final url = _urlCtrl.text.trim();
    final folder = _folderCtrl.text.trim();
    if (u.isEmpty) {
      setState(() => _error = '账户不能为空');
      return;
    }
    if (u != widget.initialUsername && p.isEmpty) {
      setState(() => _error = '更换账户后请同时输入新密码');
      return;
    }
    if (url.isEmpty) {
      setState(() => _error = '服务器地址不能为空');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await context.read<EngineClient>().saveSyncConfig(
            url: url,
            folder: folder.isEmpty ? 'MusicFlow' : folder,
            username: u,
            password: p.isEmpty ? null : p,
          );
      if (!mounted) return;
      if (r['ok'] == true) {
        Navigator.of(context).pop(true);
        return;
      }
      setState(() {
        _busy = false;
        _error = (r['error'] as String?) ?? '保存失败';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e is EngineException ? e.message : '保存失败，请重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑同步设置', style: TextStyle(fontSize: 17)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('sync_edit_username'),
                controller: _userCtrl,
                enabled: !_busy,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: '账户',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('sync_edit_password'),
                controller: _passCtrl,
                obscureText: !_showPass,
                enabled: !_busy,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: '密码（留空则不修改）',
                  hintText: '输入新密码以更换',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    onPressed: () =>
                        setState(() => _showPass = !_showPass),
                    icon: Icon(_showPass
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () =>
                          setState(() => _showAdvanced = !_showAdvanced),
                  icon: Icon(_showAdvanced
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded),
                  label: const Text('服务器与同步目录（高级）',
                      style: TextStyle(fontSize: 12.5)),
                ),
              ),
              if (_showAdvanced) ...[
                TextField(
                  key: const Key('sync_edit_url'),
                  controller: _urlCtrl,
                  enabled: !_busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    labelText: 'WebDAV 服务器地址',
                    helperText: '通常无需修改',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('sync_edit_folder'),
                  controller: _folderCtrl,
                  enabled: !_busy,
                  decoration: const InputDecoration(
                    labelText: '同步目录',
                    helperText: '不存在时会自动创建，默认 MusicFlow',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!,
                    style: const TextStyle(
                        fontSize: 12.5, color: Colors.redAccent, height: 1.4)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('sync_edit_save'),
          onPressed: _busy ? null : _save,
          child: Text(_busy ? '验证并保存中…' : '保存',
              style: const TextStyle(fontSize: 14)),
        ),
      ],
    );
  }
}
