import 'package:flutter/material.dart';

import '../../core/update_service.dart';

/// Applies the pending update and reports why when it could not start.
Future<void> installUpdate(BuildContext context, UpdateService updates) async {
  final message = await updates.install();
  if (message == null || !context.mounted) return;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
    content: Text(message),
    behavior: SnackBarBehavior.floating,
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
  ));
}

String _oneLine(String notes) {
  for (final line in notes.split('\n')) {
    final t = line.trim();
    if (t.isNotEmpty) return t;
  }
  return '';
}

/// Phone prompt shown above the player bar once an update is downloaded.
///
/// A banner rather than a dialog: it is visible on every tab, does not block
/// playback or search, and both choices (update now / skip) are one tap.
class MobileUpdateBanner extends StatelessWidget {
  const MobileUpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final updates = maybeUpdateService(context);
    if (updates == null || !updates.showPrompt) return const SizedBox.shrink();
    final info = updates.info!;
    final scheme = Theme.of(context).colorScheme;
    final note = _oneLine(info.notes);
    return Material(
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.45)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.35),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          children: [
            Icon(Icons.system_update_rounded, size: 20, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '新版本 v${info.version} 已下载',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  if (note.isNotEmpty)
                    Text(
                      note,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurface.withValues(alpha: 0.55)),
                    ),
                ],
              ),
            ),
            TextButton(
              onPressed: () => installUpdate(context, updates),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 34),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('立即更新', style: TextStyle(fontSize: 12.5)),
            ),
            IconButton(
              onPressed: updates.dismiss,
              tooltip: '放弃更新',
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: EdgeInsets.zero,
              icon: Icon(Icons.close_rounded,
                  size: 17, color: scheme.onSurface.withValues(alpha: 0.5)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Desktop prompt in the custom title bar: compact, always reachable, and
/// out of the way of the content.
class DesktopUpdatePill extends StatelessWidget {
  const DesktopUpdatePill({super.key});

  @override
  Widget build(BuildContext context) {
    final updates = maybeUpdateService(context);
    if (updates == null || !updates.showPrompt) return const SizedBox.shrink();
    final info = updates.info!;
    final scheme = Theme.of(context).colorScheme;
    final note = _oneLine(info.notes);
    return Tooltip(
      message: note.isEmpty ? '点击立即更新' : 'v${info.version}\n$note',
      child: Container(
        height: 24,
        margin: const EdgeInsets.only(right: 6),
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              borderRadius: const BorderRadius.horizontal(
                  left: Radius.circular(12)),
              onTap: () => installUpdate(context, updates),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(9, 0, 8, 0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.system_update_rounded,
                        size: 13, color: scheme.primary),
                    const SizedBox(width: 5),
                    Text(
                      '新版本 v${info.version} · 立即更新',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface.withValues(alpha: 0.85),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Container(
              width: 1,
              height: 12,
              color: scheme.onSurface.withValues(alpha: 0.12),
            ),
            InkWell(
              borderRadius: const BorderRadius.horizontal(
                  right: Radius.circular(12)),
              onTap: updates.dismiss,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Icon(Icons.close_rounded,
                    size: 12,
                    color: scheme.onSurface.withValues(alpha: 0.55)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
