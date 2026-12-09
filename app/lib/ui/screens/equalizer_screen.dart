import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/eq_controller.dart';
import '../../core/player_controller.dart';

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
    // Both the controller and the desktop equalizer it owns are ChangeNotifiers;
    // leaking them meant every visit to this screen left one behind.
    _eq?.removeListener(_refresh);
    _eq?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final eq = _eq;

    final body = !_ready || eq == null
        ? const Center(child: CircularProgressIndicator())
        : !eq.supported
            ? _unsupported(scheme)
            : ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                children: [
                  _header(eq, scheme),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    value: eq.enabled,
                    onChanged: eq.setEnabled,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('启用均衡器', style: TextStyle(fontSize: 14.5)),
                    subtitle: Text(eq.backendLabel,
                        style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurface.withValues(alpha: 0.4))),
                  ),
                  const SizedBox(height: 10),
                  Text('预设',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: scheme.primary)),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final name in EqController.presets.keys)
                        _presetChip(name, eq, scheme),
                    ],
                  ),
                  const SizedBox(height: 22),
                  _sliders(eq, scheme),
                ],
              );

    if (widget.embedded) return body;
    return Scaffold(appBar: AppBar(title: const Text('均衡器')), body: body);
  }

  Widget _header(EqController eq, ColorScheme scheme) {
    return Row(
      children: [
        Icon(Icons.equalizer_rounded, size: 18, color: scheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            eq.supported
                ? '调节各频段增益，改变实际输出的声音'
                : '当前平台不支持多段均衡器',
            style: TextStyle(
                fontSize: 12, color: scheme.onSurface.withValues(alpha: 0.5)),
          ),
        ),
        if (eq.enabled)
          TextButton(
            onPressed: eq.reset,
            child: const Text('重置', style: TextStyle(fontSize: 12)),
          ),
      ],
    );
  }

  Widget _presetChip(String name, EqController eq, ColorScheme scheme) {
    return ActionChip(
      label: Text(name, style: const TextStyle(fontSize: 12.5)),
      onPressed: eq.enabled ? () => eq.applyPreset(name) : null,
      backgroundColor: scheme.onSurface.withValues(alpha: 0.06),
      side: BorderSide.none,
      visualDensity: VisualDensity.compact,
    );
  }

  Widget _sliders(EqController eq, ColorScheme scheme) {
    final bands = eq.bands;
    if (bands.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Text(eq.enabled ? '正在读取频段…' : '启用后可调节各频段',
            style: TextStyle(
                fontSize: 12.5, color: scheme.onSurface.withValues(alpha: 0.4))),
      );
    }
    return Container(
      height: 250,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: 0.035),
        borderRadius: BorderRadius.circular(14),
      ),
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
                              ? scheme.onSurface.withValues(alpha: 0.35)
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
                      style: TextStyle(
                          fontSize: 9.5,
                          color: scheme.onSurface.withValues(alpha: 0.45)),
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
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.info_outline_rounded,
                size: 44, color: scheme.onSurface.withValues(alpha: 0.25)),
            const SizedBox(height: 14),
            const Text('当前平台不支持多段均衡器',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Text(
              '多段 EQ 依赖平台音频效果管线：Android 用原生 AudioEffect，桌面端用 libmpv 音频滤镜。',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: scheme.onSurface.withValues(alpha: 0.45)),
            ),
          ],
        ),
      ),
    );
  }
}