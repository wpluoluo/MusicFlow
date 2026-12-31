import 'package:flutter/material.dart';

/// Centered large-type floating card shown while listening / executing / TTS.
///
/// Displays: live recognized text -> executing spinner -> big result text, plus
/// four one-tap quick buttons that work without speech recognition at all.
/// Tapping the card or outside it closes immediately (quick buttons win their
/// own tap arena and never bubble to close before running).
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
    this.onOpenSpeechSettings,
    this.offlineModelDownloading = false,
    this.offlineModelProgress = 0.0,
    this.offlineModelStage = 'download',
    this.onDownloadOfflineModel,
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
  final VoidCallback? onOpenSpeechSettings;
  final bool offlineModelDownloading;
  final double offlineModelProgress;
  final String offlineModelStage;
  final VoidCallback? onDownloadOfflineModel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxH = MediaQuery.of(context).size.height * 0.88;

    return Positioned.fill(
      child: Material(
        color: Colors.transparent,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onClose,
          child: ColoredBox(
            color: Colors.black.withValues(alpha: 0.42),
            child: SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: 560, maxHeight: maxH),
                    child: SingleChildScrollView(
                      child: GestureDetector(
                        onTap: onClose,
                        child: Container(
                          key: const Key('voice_overlay_card'),
                          padding: const EdgeInsets.fromLTRB(22, 20, 18, 20),
                          decoration: BoxDecoration(
                            color: scheme.surface,
                            borderRadius: BorderRadius.circular(26),
                            border: Border.all(
                                color:
                                    scheme.primary.withValues(alpha: 0.35)),
                            boxShadow: const [
                              BoxShadow(
                                  color: Color(0x40000000),
                                  blurRadius: 30,
                                  offset: Offset(0, 12)),
                            ],
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment:
                                CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  if (busy)
                                    SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2.8,
                                          color: scheme.primary),
                                    )
                                  else
                                    Icon(
                                      listening
                                          ? Icons.mic_rounded
                                          : Icons.record_voice_over_rounded,
                                      size: 28,
                                      color: scheme.primary,
                                    ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(statusLabel,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 17,
                                            fontWeight: FontWeight.w700,
                                            color: scheme.onSurface)),
                                  ),
                                  IconButton(
                                    onPressed: onClose,
                                    tooltip: '关闭',
                                    icon: Icon(Icons.close_rounded,
                                        color: scheme.onSurface
                                            .withValues(alpha: 0.6)),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              if (heardText.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: Text(
                                    heardText,
                                    key: const Key('voice_heard_text'),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 22,
                                        fontWeight: FontWeight.w600,
                                        color: scheme.onSurface
                                            .withValues(alpha: 0.82)),
                                  ),
                                ),
                              if (replyText.isNotEmpty)
                                Text(
                                  replyText,
                                  key: const Key('voice_reply_text'),
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 26,
                                      height: 1.25,
                                      fontWeight: FontWeight.w800,
                                      color: scheme.primary),
                                )
                              else if (heardText.isEmpty)
                                Text(
                                  listening
                                      ? '请说出歌名或指令，例如「播放晴天」'
                                      : '正在准备…',
                                  style: TextStyle(
                                      fontSize: 20,
                                      height: 1.3,
                                      color: scheme.onSurface
                                          .withValues(alpha: 0.65)),
                                ),
                              if (offlineModelDownloading) ...[
                                const SizedBox(height: 12),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: LinearProgressIndicator(
                                    key: const Key(
                                        'voice_offline_model_progress'),
                                    value: offlineModelProgress
                                        .clamp(0.0, 1.0),
                                    minHeight: 6,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  offlineModelStage == 'extract'
                                      ? '正在解压校验本地语音模型…'
                                      : '正在下载本地语音模型… ${(offlineModelProgress.clamp(0.0, 1.0) * 100).round()}%',
                                  key: const Key(
                                      'voice_offline_model_progress_label'),
                                  style: TextStyle(
                                      fontSize: 13,
                                      color: scheme.onSurface
                                          .withValues(alpha: 0.65)),
                                ),
                              ],
                              if (onDownloadOfflineModel != null ||
                                  onOpenSpeechSettings != null) ...[
                                const SizedBox(height: 12),
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 8,
                                  children: [
                                    if (onDownloadOfflineModel != null)
                                      FilledButton.icon(
                                        key: const Key(
                                            'voice_download_offline_model'),
                                        onPressed: offlineModelDownloading
                                            ? null
                                            : onDownloadOfflineModel,
                                        icon: Icon(
                                            offlineModelDownloading
                                                ? Icons.downloading_rounded
                                                : Icons.download_rounded,
                                            size: 20),
                                        label: Text(
                                            offlineModelDownloading
                                                ? '下载中'
                                                : '下载本地语音模型（约 21 MB）',
                                            style:
                                                const TextStyle(fontSize: 15)),
                                      ),
                                    if (onOpenSpeechSettings != null)
                                      FilledButton.tonalIcon(
                                        key: const Key('voice_open_settings'),
                                        onPressed: onOpenSpeechSettings,
                                        icon: const Icon(
                                            Icons.settings_rounded,
                                            size: 20),
                                        label: const Text('去开启系统语音服务',
                                            style: TextStyle(fontSize: 15)),
                                      ),
                                  ],
                                ),
                              ],
                              const SizedBox(height: 18),
                              Text('快捷指令（不用开口）',
                                  style: TextStyle(
                                      fontSize: 13,
                                      color: scheme.onSurface
                                          .withValues(alpha: 0.55))),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: _QuickBtn(
                                      buttonKey: const Key('voice_quick_liked'),
                                      icon: Icons.favorite_rounded,
                                      label: '播放我喜欢',
                                      onTap: onQuickLiked,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: _QuickBtn(
                                      buttonKey: const Key('voice_quick_next'),
                                      icon: Icons.skip_next_rounded,
                                      label: '下一首',
                                      onTap: onQuickNext,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: _QuickBtn(
                                      buttonKey:
                                          const Key('voice_quick_play_pause'),
                                      icon: primaryPlayLabel == '暂停播放'
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                      label: primaryPlayLabel,
                                      onTap: onQuickPlayPause,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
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
      height: 54,
      child: FilledButton.tonalIcon(
        key: buttonKey,
        onPressed: onTap,
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16)),
        ),
        icon: Icon(icon, size: 20, color: scheme.primary),
        label: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label,
              maxLines: 1,
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface)),
        ),
      ),
    );
  }
}
