import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/eq_controller.dart';
import '../../core/player_controller.dart';
import '../widgets/section_card.dart';

class EqualizerScreen extends StatefulWidget {
  const EqualizerScreen({super.key, this.embedded = false});
  final bool embedded;

  @override
  State<EqualizerScreen> createState() => _EqualizerScreenState();
}

class _EqualizerScreenState extends State<EqualizerScreen> {
  EqController? _eq;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _boot());
  }

  Future<void> _boot() async {
    final player = context.read<PlayerController>();
    final eq = EqController(
      player: player.player,
      androidEq: player.equalizer,
    );
    eq.addListener(_refresh);
    await eq.init(mpv: player.mpv);
    if (!mounted) return;
    setState(() {
      _eq = eq;
      _ready = true;
    });
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _eq?.removeListener(_refresh);
    _eq?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final eq = _eq;

    final Widget content;
    if (!_ready || eq == null) {
      content = const Center(child: CircularProgressIndicator());
    } else if (!eq.supported) {
      content = Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: _unsupported(scheme),
        ),
      );
    } else {
      content = Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
            children: [
              SectionGroupTitle(
                '均衡器',
                subtitle: eq.supported ? '调节各频段增益，改变实际输出的声音' : '',
              ),
              SectionCard(
                children: [
                  sectionCardTile(
                    context: context,
                    icon: Icons.equalizer_rounded,
                    title: '启用均衡器',
                    subtitle: eq.backendLabel,
                    onTap: () => eq.setEnabled(!eq.enabled),
                    trailing: Switch(
                      value: eq.enabled,
                      onChanged: eq.setEnabled,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text('调节各频段增益，改变实际输出的声音',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: scheme.onSurface.withValues(alpha: 0.62))),
                        ),
                        if (eq.enabled)
                          TextButton(
                            onPressed: eq.reset,
                            child: const Text('重置', style: TextStyle(fontSize: 12)),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SectionGroupTitle('预设', subtitle: '一键切换常见听感曲线'),
              SectionCard(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final name in EqController.presets.keys)
                        _presetChip(name, eq, scheme),
                    ],
                  ),
                ],
              ),
              const SectionGroupTitle('频段微调', subtitle: '范围 -12 dB 至 +12 dB'),
              SectionCard(
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
                children: [_sliders(eq, scheme)],
              ),
            ],
          ),
        ),
      );
    }

    if (widget.embedded) return content;
    return Scaffold(appBar: AppBar(title: const Text('均衡器')), body: content);
  }

  Widget _presetChip(String name, EqController eq, ColorScheme scheme) {
    return ActionChip(
      label: Text(name, style: const TextStyle(fontSize: 12.5)),
      onPressed: eq.enabled ? () => eq.applyPreset(name) : null,
      backgroundColor: scheme.onSurface.withValues(alpha: 0.06),
      side: BorderSide(color: scheme.onSurface.withValues(alpha: 0.08)),
      visualDensity: VisualDensity.compact,
    );
  }

  Widget _sliders(EqController eq, ColorScheme scheme) {
    final bands = eq.bands;
    if (bands.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Center(
          child: Text(eq.enabled ? '正在读取频段…' : '启用后可调节各频段',
              style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurface.withValues(alpha: 0.58))),
        ),
      );
    }
    return SizedBox(
      height: 250,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final b in bands)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(
                      b.gain.toStringAsFixed(1),
                      style: TextStyle(
                          fontSize: 9.5,
                          color: b.gain.abs() < 0.05
                              ? scheme.onSurface.withValues(alpha: 0.45)
                              : scheme.primary),
                    ),
                    const SizedBox(height: 4),
                    Expanded(
                      child: RotatedBox(
                        quarterTurns: 3,
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape:
                                const RoundSliderThumbShape(enabledThumbRadius: 6),
                            overlayShape:
                                const RoundSliderOverlayShape(overlayRadius: 12),
                          ),
                          child: Slider(
                            value: b.gain.clamp(-12.0, 12.0),
                            min: -12,
                            max: 12,
                            onChanged: eq.enabled ? b.onChanged : null,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      b.label,
                      maxLines: 1,
                      style: TextStyle(
                          fontSize: 9.5,
                          color: scheme.onSurface.withValues(alpha: 0.6)),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _unsupported(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: SectionCard(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.info_outline_rounded,
                  size: 44, color: scheme.primary.withValues(alpha: 0.7)),
              const SizedBox(height: 14),
              Text('当前平台不支持多段均衡器',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface)),
              const SizedBox(height: 8),
              Text(
                '多段均衡通过系统音频效果管线实时处理声音，不会改变原始音频文件。',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: scheme.onSurface.withValues(alpha: 0.62)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
