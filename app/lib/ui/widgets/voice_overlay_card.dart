import 'package:flutter/material.dart';

/// Floating card shown only while a voice session is actually active
/// (listening / executing / speaking).
///
/// Displays live recognized text, a short reply, and four one-tap quick
/// commands that work without speech recognition. Tapping outside the card or
/// the close button ends the session immediately.
class VoiceOverlayCard extends StatelessWidget {
  const VoiceOverlayCard({
    super.key,
    required this.statusLabel,
    required this.busy,
    required this.listening,
    required this.heardText,
    required this.replyText,
    required this.primaryPlayLabel,
    required this.onClose,
    required this.onQuickLiked,
    required this.onQuickNext,
    required this.onQuickPlayPause,
    required this.onQuickRoam,
  });

  final String statusLabel;
  final bool busy;
  final bool listening;
  final String heardText;
  final String replyText;
  final String primaryPlayLabel;
  final VoidCallback onClose;
  final VoidCallback onQuickLiked;
  final VoidCallback onQuickNext;
  final VoidCallback onQuickPlayPause;
  final VoidCallback onQuickRoam;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxH = MediaQuery.of(context).size.height * 0.86;

    return Positioned.fill(
      child: Material(
        color: Colors.transparent,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onClose,
          child: ColoredBox(
            color: Colors.black.withValues(alpha: 0.32),
            child: SafeArea(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: 520, maxHeight: maxH),
                    child: SingleChildScrollView(
                      child: GestureDetector(
                        onTap: onClose,
                        child: Container(
                          key: const Key('voice_overlay_card'),
                          padding: const EdgeInsets.fromLTRB(16, 14, 10, 16),
                          decoration: BoxDecoration(
                            color: scheme.surface,
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(
                                color: scheme.outlineVariant
                                    .withValues(alpha: 0.55)),
                            boxShadow: const [
                              BoxShadow(
                                  color: Color(0x33000000),
                                  blurRadius: 28,
                                  offset: Offset(0, 10)),
                            ],
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 32,
                                    height: 32,
                                    decoration: BoxDecoration(
                                      color: scheme.primary
                                          .withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(11),
                                    ),
                                    child: busy
                                        ? Padding(
                                            padding: const EdgeInsets.all(8),
                                            child: CircularProgressIndicator(
                                                strokeWidth: 2.2,
                                                color: scheme.primary),
                                          )
                                        : Icon(
                                            listening
                                                ? Icons.mic_rounded
                                                : Icons.graphic_eq_rounded,
                                            size: 18,
                                            color: scheme.primary,
                                          ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(statusLabel,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 14,
                                            height: 1.25,
                                            fontWeight: FontWeight.w600,
                                            color: scheme.onSurface
                                                .withValues(alpha: 0.78))),
                                  ),
                                  IconButton(
                                    onPressed: onClose,
                                    tooltip: '关闭',
                                    padding: const EdgeInsets.all(6),
                                    constraints: const BoxConstraints(
                                        minWidth: 32, minHeight: 32),
                                    visualDensity: VisualDensity.compact,
                                    icon: Icon(Icons.close_rounded,
                                        size: 18,
                                        color: scheme.onSurface
                                            .withValues(alpha: 0.55)),
                                  ),
                                ],
                              ),
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (heardText.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 12),
                                        child: Text(
                                          heardText,
                                          key: const Key('voice_heard_text'),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                              fontSize: 18,
                                              height: 1.3,
                                              fontWeight: FontWeight.w600,
                                              color: scheme.onSurface
                                                  .withValues(alpha: 0.86)),
                                        ),
                                      ),
                                    if (replyText.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 10),
                                        child: Text(
                                          replyText,
                                          key: const Key('voice_reply_text'),
                                          maxLines: 4,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                              fontSize: 21,
                                              height: 1.3,
                                              fontWeight: FontWeight.w700,
                                              color: scheme.primary),
                                        ),
                                      )
                                    else if (heardText.isEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 12),
                                        child: Text(
                                          listening
                                              ? '请说出歌名或指令，例如「播放晴天」'
                                              : '正在准备…',
                                          style: TextStyle(
                                              fontSize: 15,
                                              height: 1.35,
                                              color: scheme.onSurface
                                                  .withValues(alpha: 0.62)),
                                        ),
                                      ),
                                    Padding(
                                      padding: const EdgeInsets.only(top: 14),
                                      child: Divider(
                                          height: 1,
                                          thickness: 1,
                                          color: scheme.outlineVariant
                                              .withValues(alpha: 0.42)),
                                    ),
                                    const SizedBox(height: 10),
                                    Text('快捷指令',
                                        style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                            color: scheme.onSurface
                                                .withValues(alpha: 0.5))),
                                    const SizedBox(height: 8),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: _QuickBtn(
                                            buttonKey:
                                                const Key('voice_quick_liked'),
                                            icon: Icons.favorite_rounded,
                                            label: '播放我喜欢',
                                            onTap: onQuickLiked,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: _QuickBtn(
                                            buttonKey:
                                                const Key('voice_quick_next'),
                                            icon: Icons.skip_next_rounded,
                                            label: '下一首',
                                            onTap: onQuickNext,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: _QuickBtn(
                                            buttonKey: const Key(
                                                'voice_quick_play_pause'),
                                            icon: primaryPlayLabel == '暂停播放'
                                                ? Icons.pause_rounded
                                                : Icons.play_arrow_rounded,
                                            label: primaryPlayLabel,
                                            onTap: onQuickPlayPause,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: _QuickBtn(
                                            buttonKey:
                                                const Key('voice_quick_roam'),
                                            icon: Icons.auto_awesome_rounded,
                                            label: '随机漫游',
                                            onTap: onQuickRoam,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickBtn extends StatelessWidget {
  const _QuickBtn({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 44,
      child: OutlinedButton.icon(
        key: buttonKey,
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          foregroundColor: scheme.onSurface,
          backgroundColor: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
          side: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.55)),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
        ),
        icon: Icon(icon, size: 17, color: scheme.primary),
        label: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label,
              maxLines: 1,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface)),
        ),
      ),
    );
  }
}

/// Small bottom banner for non-blocking voice status: offline model download
/// progress, download failure with retry, or a missing permission/settings
/// hint. It never dims the page and does not block the rest of the UI.
class VoiceNoticeBanner extends StatelessWidget {
  const VoiceNoticeBanner({
    super.key,
    required this.title,
    this.message = '',
    this.showProgress = false,
    this.progress,
    this.actionLabel,
    this.onAction,
    required this.onClose,
  });

  final String title;
  final String message;
  final bool showProgress;
  final double? progress;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final p = progress?.clamp(0.0, 1.0);
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(14, 0, 14, 88),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Container(
              key: const Key('voice_notice_banner'),
              padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
              decoration: BoxDecoration(
                color: scheme.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.55)),
                boxShadow: const [
                  BoxShadow(
                      color: Color(0x33000000),
                      blurRadius: 24,
                      offset: Offset(0, 8)),
                ],
              ),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(
                        showProgress
                            ? Icons.download_rounded
                            : Icons.info_outline_rounded,
                        size: 18,
                        color: scheme.primary),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 14,
                                height: 1.25,
                                fontWeight: FontWeight.w600,
                                color: scheme.onSurface)),
                        if (message.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(message,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 12.5,
                                    height: 1.3,
                                    color: scheme.onSurface
                                        .withValues(alpha: 0.62))),
                          ),
                        if (showProgress)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(3),
                              child: LinearProgressIndicator(
                                key: const Key('voice_notice_progress'),
                                value: p,
                                minHeight: 4,
                                backgroundColor:
                                    scheme.primary.withValues(alpha: 0.12),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (actionLabel != null && onAction != null)
                    TextButton(
                      key: const Key('voice_notice_action'),
                      onPressed: onAction,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                      ),
                      child: Text(actionLabel!,
                          style: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w600)),
                    ),
                  IconButton(
                    key: const Key('voice_notice_close'),
                    onPressed: onClose,
                    tooltip: '关闭',
                    padding: const EdgeInsets.all(5),
                    constraints:
                        const BoxConstraints(minWidth: 30, minHeight: 30),
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded,
                        size: 17,
                        color: scheme.onSurface.withValues(alpha: 0.5)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
