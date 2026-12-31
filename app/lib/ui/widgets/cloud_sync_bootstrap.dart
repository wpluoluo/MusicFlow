import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/cloud_sync_coordinator.dart';
import '../../core/engine_client.dart';
import '../../core/library_store.dart';
import 'fnos_sync_section.dart';

/// Runs once after the app starts (not only when Settings is opened):
/// - already logged in with auto-sync on: runs a silent sync right away and
///   refreshes [LibraryStore] so local pages immediately show cloud changes;
/// - not logged in yet: pops the account/password login dialog once, and after
///   a successful login immediately runs sync and refreshes [LibraryStore].
///
/// The dialog text is owned by [showCloudSyncLoginDialog] and never includes a
/// server address or brand wording. Cancelling the dialog leaves local data
/// untouched and never loops a second prompt during the same launch.
class CloudSyncBootstrap extends StatefulWidget {
  const CloudSyncBootstrap({
    super.key,
    required this.child,
    this.initialDelay = const Duration(seconds: 1),
  });

  final Widget child;
  final Duration initialDelay;

  @override
  State<CloudSyncBootstrap> createState() => _CloudSyncBootstrapState();
}

class _CloudSyncBootstrapState extends State<CloudSyncBootstrap> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  Future<void> _bootstrap() async {
    if (widget.initialDelay > Duration.zero) {
      await Future<void>.delayed(widget.initialDelay);
    }
    if (!mounted) return;
    final engine = context.read<EngineClient>();
    Map<String, dynamic>? cfg;
    try {
      cfg = await engine.syncConfig();
    } catch (_) {
      return;
    }
    if (!mounted) return;

    final libStore = context.read<LibraryStore>();
    final coord = CloudSyncCoordinator.instance
      ..attach(engine: engine, library: libStore);

    if (cfg['loggedIn'] == true) {
      var ranOpenSync = false;
      if (cfg['autoSync'] != false && !CloudSyncSession.startupSyncAttempted) {
        CloudSyncSession.startupSyncAttempted = true;
        ranOpenSync = true;
        await coord.syncOnOpen();
      }
      if (!ranOpenSync && mounted) {
        try {
          await libStore.refresh(silent: true);
        } catch (_) {}
      }
      return;
    }

    if (CloudSyncSession.loginPromptedThisLaunch) return;
    CloudSyncSession.loginPromptedThisLaunch = true;
    final ok = await showCloudSyncLoginDialog(
      context,
      barrierDismissible: false,
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    CloudSyncSession.startupSyncAttempted = true;
    coord.markOpenSyncDone();
    Map<String, dynamic> r;
    try {
      r = await engine.runSync();
    } catch (e) {
      r = <String, dynamic>{'ok': false, 'error': '$e'};
    }
    coord.noteExternalSyncCompleted();
    if (!mounted) return;
    try {
      await libStore.refresh(silent: true);
    } catch (_) {}
    final msg = r['ok'] == true
        ? ((r['message'] as String?)?.isNotEmpty == true
              ? r['message'] as String
              : '同步完成')
        : ((r['error'] as String?) ?? '同步失败，请稍后重试');
    messenger?.showSnackBar(
      SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
