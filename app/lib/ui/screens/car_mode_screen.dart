import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/car_bluetooth_service.dart';
import '../../core/car_voice_bridge.dart';
import '../../core/library_store.dart';
import '../../core/lyrics.dart';
import '../../core/models.dart';
import '../../core/play_mode.dart';
import '../../core/player_controller.dart';
import '../../core/settings_store.dart';
import '../widgets/artwork.dart';

/// CarPlay-inspired fixed dark driving mode.
///
/// Glanceable, one-tap controls only. No white breathing rings or spectrum
/// walls: large artwork, a draggable seek slider, two fixed-height lyric lines,
/// a 5-button transport row (mode, prev, big play, next, like) and three equal
/// card actions below ("选歌/歌单", "加歌单", "下载").
class CarModeScreen extends StatefulWidget {
  const CarModeScreen({super.key, this.autoPlay = false});

  /// When true and nothing is loaded, resumes the saved queue after mount.
  final bool autoPlay;

  @override
  State<CarModeScreen> createState() => _CarModeScreenState();
}

const Color _bg = Color(0xFF0E0F13);
const Color _card = Color(0xFF171A21);
const Color _cardHi = Color(0xFF212632);
const Color _muted = Color(0xFFB7BBC6);
const Color _dim = Color(0xFF8C92A0);
const Color _likeRed = Color(0xFFFF4D55);

class _CarModeScreenState extends State<CarModeScreen>
    with WidgetsBindingObserver {
  List<LyricLine> _lyrics = const [];
  String _lyricKey = '';
  bool _showLyrics = true;
  bool _roamBusy = false;
  bool _addingToPlaylist = false;
  double? _dragValueMs;
  String _sourceLabel = '当前播放';

  Timer? _clockTimer;
  Timer? _disconnectTimer;
  bool _disconnectDialogShowing = false;
  Route<void>? _disconnectDialogRoute;
  StreamSubscription<String>? _carConnSub;
  StreamSubscription<String>? _carDiscSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(WakelockPlus.enable().catchError((_) {}));
    CarBluetoothService.instance.isCarScreenOpen = true;
    CarVoiceBridge.onCarScreenChanged?.call(true);
    CarVoiceBridge.onExitCarScreen = _exitCar;
    CarBluetoothService.instance.addListener(_onBluetoothStateChanged);

    _clockTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() {});
    });
    _carConnSub = CarBluetoothService.instance.carConnectedEvents.listen((_) {
      // Reconnected before or after the debounce window: stay in car mode.
      _disconnectTimer?.cancel();
      _disconnectTimer = null;
      if (CarBluetoothService.instance.connectedCarId != null) {
        _closeDisconnectDialog();
      }
    });
    _carDiscSub =
        CarBluetoothService.instance.carDisconnectedEvents.listen((_) {
      _scheduleDisconnectPrompt();
    });

    if (widget.autoPlay) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(context.read<PlayerController>().resumeSaved());
      });
    }
  }

  void _onBluetoothStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(WakelockPlus.disable().catchError((_) {}));
    } else if (state == AppLifecycleState.resumed) {
      unawaited(WakelockPlus.enable().catchError((_) {}));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clockTimer?.cancel();
    _disconnectTimer?.cancel();
    unawaited(_carConnSub?.cancel());
    unawaited(_carDiscSub?.cancel());
    _disconnectDialogShowing = false;
    final discRoute = _disconnectDialogRoute;
    _disconnectDialogRoute = null;
    if (discRoute != null && discRoute.isCurrent) {
      try {
        discRoute.navigator?.pop();
      } catch (_) {}
    }
    CarBluetoothService.instance.removeListener(_onBluetoothStateChanged);
    CarBluetoothService.instance.isCarScreenOpen = false;
    CarVoiceBridge.onCarScreenChanged?.call(false);
    if (CarVoiceBridge.onExitCarScreen == _exitCar) {
      CarVoiceBridge.onExitCarScreen = null;
    }
    unawaited(WakelockPlus.disable().catchError((_) {}));
    super.dispose();
  }

  void _scheduleDisconnectPrompt() {
    if (!mounted) return;
    _disconnectTimer?.cancel();
    // Short debounce absorbs A2DP/HFP profile re-negotiation blips.
    _disconnectTimer = Timer(const Duration(milliseconds: 2500), () {
      if (!mounted) return;
      if (CarBluetoothService.instance.connectedCarId != null) return;
      bool autoExit = false;
      try {
        autoExit = context.read<SettingsStore>().carAutoExitOnDisconnect;
      } catch (_) {}
      if (autoExit) {
        _exitCar();
      } else {
        _showDisconnectDialog();
      }
    });
  }

  void _closeDisconnectDialog() {
    final route = _disconnectDialogRoute;
    _disconnectDialogRoute = null;
    _disconnectDialogShowing = false;
    if (route != null && route.isCurrent) {
      try {
        route.navigator?.pop();
      } catch (_) {}
    }
  }

  Future<void> _showDisconnectDialog() async {
    if (!mounted || _disconnectDialogShowing) return;
    _disconnectDialogShowing = true;
    final nav = Navigator.of(context);
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (dctx) => AlertDialog(
        backgroundColor: _card,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24)),
        title: const Text('车机蓝牙已断开',
            style: TextStyle(
                fontSize: 24, fontWeight: FontWeight.w700, color: Colors.white)),
        content: const Text('音乐不会停止。要退出车载界面回到手机，还是继续留在车载界面？',
            style: TextStyle(fontSize: 18, height: 1.4, color: _muted)),
        actionsPadding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        actions: [
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 60,
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(dctx).pop(),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white24),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16)),
                    ),
                    child: const Text('留在车载界面',
                        style: TextStyle(fontSize: 17)),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 60,
                  child: FilledButton(
                    onPressed: () {
                      Navigator.of(dctx).pop();
                      _exitCar();
                    },
                    child: const Text('退出车载（音乐继续播）',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 16)),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
    _disconnectDialogRoute = route;
    try {
      await nav.push(route);
    } finally {
      if (_disconnectDialogRoute == route) {
        _disconnectDialogRoute = null;
      }
      _disconnectDialogShowing = false;
    }
  }

  void _exitCar() {
    if (!mounted) return;
    // Music keeps playing: close dialogs above us, then pop only car screen.
    _closeDisconnectDialog();
    final route = ModalRoute.of(context);
    final nav = Navigator.of(context);
    if (route == null) {
      if (nav.canPop()) nav.pop();
      return;
    }
    for (var i = 0;
        i < 5 && route.isActive && !route.isCurrent && nav.canPop();
        i++) {
      nav.pop();
    }
    if (mounted && route.isCurrent && nav.canPop()) {
      nav.pop();
    }
  }

  void _syncLyrics(Song song, String? raw) {
    final key = song.key;
    if (key == _lyricKey) return;
    _lyricKey = key;
    _lyrics = raw == null ? const [] : parseLrc(raw);
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        backgroundColor: _cardHi,
        content: Text(message,
            style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: Colors.white)),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(milliseconds: 2200),
      ));
  }

  String get _clockText {
    final now = DateTime.now();
    final h = now.hour.toString().padLeft(2, '0');
    final m = now.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<PlayerController>();
    final song = p.currentSong;
    final scheme = Theme.of(context).colorScheme;
    final accent = scheme.primary;
    final onAccent = scheme.onPrimary;

    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, c) {
            if (song == null) return _buildEmptyState(p, accent, c);
            _syncLyrics(song, p.current?.lyric);

            final wide = c.maxWidth > c.maxHeight;
            final compact = c.maxHeight < 500;
            final hPad = wide ? 18.0 : 14.0;
            final vPad = wide ? 6.0 : 8.0;
            final innerW = c.maxWidth - hPad * 2;
            final innerH = c.maxHeight - vPad * 2;
            final narrowTop =
                innerW < 520 || (innerW < 620 && innerH >= 480);
            final topBarH = narrowTop ? 100.0 : (compact ? 58.0 : 64.0);
            final row1H = compact ? 54.0 : 60.0;
            final btn2H = compact ? 54.0 : 56.0;

            final transport =
                _transportRow(p, song, accent, onAccent, compact, row1H);
            final actionTray = _actionTray(song, compact, btn2H);

            return Padding(
              padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
              child: Column(
                children: [
                  SizedBox(
                    height: topBarH,
                    child: _topBar(p, accent, onAccent, narrowTop, compact),
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, mc) => wide
                          ? _wideMiddle(p, song, accent, compact, mc.maxHeight)
                          : _portraitMiddle(
                              p, song, accent, compact, mc.maxHeight),
                    ),
                  ),
                  const SizedBox(height: 6),
                  transport,
                  const SizedBox(height: 6),
                  actionTray,
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  // ---- Top status bar ----

  Widget _topBar(PlayerController p, Color accent, Color onAccent,
      bool narrowTop, bool compact) {
    final badge = _carBadge();
    final sourceChip = _sourceCapsule(accent);
    final voiceBtn = _voiceButton(accent, onAccent, 56);
    final micBtn = _micToggleButton();
    final exitBtn = _exitButton();

    if (narrowTop) {
      return Column(
        children: [
          SizedBox(
            height: 40,
            child: Row(
              children: [
                Text(_clockText,
                    style: const TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w800,
                        color: Colors.white)),
                const SizedBox(width: 8),
                Expanded(child: badge),
                const SizedBox(width: 6),
                Flexible(flex: 2, child: sourceChip),
              ],
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 56,
            child: Row(
              children: [
                Expanded(child: voiceBtn),
                const SizedBox(width: 8),
                micBtn,
                const SizedBox(width: 8),
                exitBtn,
              ],
            ),
          ),
        ],
      );
    }

    return SizedBox(
      height: compact ? 58 : 64,
      child: Row(
        children: [
          Text(_clockText,
              style: TextStyle(
                  fontSize: compact ? 21 : 25,
                  fontWeight: FontWeight.w800,
                  color: Colors.white)),
          const SizedBox(width: 12),
          Expanded(
            child: Row(
              children: [
                Flexible(flex: 2, child: badge),
                const SizedBox(width: 8),
                Flexible(flex: 3, child: sourceChip),
              ],
            ),
          ),
          const SizedBox(width: 12),
          voiceBtn,
          const SizedBox(width: 8),
          micBtn,
          const SizedBox(width: 8),
          exitBtn,
        ],
      ),
    );
  }

  Widget _carBadge() {
    final carName = CarBluetoothService.instance.connectedCarName;
    final connected = carName != null && carName.isNotEmpty;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: _card,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              connected
                  ? Icons.bluetooth_connected_rounded
                  : Icons.directions_car_rounded,
              size: 15,
              color: connected ? const Color(0xFF64B5F6) : _muted,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                connected ? carName : '车载模式',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _muted),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sourceCapsule(Color accent) {
    return Align(
      alignment: Alignment.centerLeft,
      child: GestureDetector(
        key: const Key('car_source_capsule'),
        onTap: _openSourcePicker,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 220),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: accent.withValues(alpha: 0.35)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.queue_music_rounded, size: 15, color: accent),
              const SizedBox(width: 5),
              Flexible(
                child: Text(_sourceLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: accent)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _voiceButton(Color accent, Color onAccent, double height) {
    return Align(
      alignment: Alignment.centerRight,
      child: GestureDetector(
        onTap: _onVoiceTap,
        child: Container(
          key: const Key('car_voice_button'),
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 15),
          decoration: BoxDecoration(
            color: accent,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.mic_rounded, size: 23, color: onAccent),
              const SizedBox(width: 7),
              Text('语音点歌',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: onAccent)),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _onVoiceTap() async {
    if (CarVoiceBridge.onVoiceTap != null) {
      try {
        await CarVoiceBridge.triggerVoice();
      } catch (_) {
        _toast('语音助手暂不可用，请重试');
      }
    } else {
      CarVoiceBridge.onVoiceUnavailable?.call();
      _toast('语音助手正在初始化或未开启');
    }
  }

  Widget _micToggleButton() {
    return ValueListenableBuilder<bool>(
      valueListenable: CarVoiceBridge.micEnabled,
      builder: (context, enabled, _) {
        return GestureDetector(
          onTap: () => unawaited(CarVoiceBridge.toggleMic()),
          child: Tooltip(
            message: enabled ? '关闭语音麦克风' : '开启语音麦克风',
            child: Container(
              key: const Key('car_mic_toggle'),
              width: 48,
              height: 56,
              decoration: BoxDecoration(
                color: enabled ? _cardHi : _likeRed.withValues(alpha: 0.22),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(
                enabled ? Icons.mic_rounded : Icons.mic_off_rounded,
                size: 22,
                color: enabled ? Colors.white70 : _likeRed,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _exitButton() {
    return GestureDetector(
      key: const Key('car_exit_button'),
      onTap: _exitCar,
      child: Container(
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: _cardHi,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.logout_rounded, size: 20, color: Colors.white),
            SizedBox(width: 6),
            Text('退出',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Colors.white)),
          ],
        ),
      ),
    );
  }

  // ---- Middle area ----

  Widget _wideMiddle(PlayerController p, Song song, Color accent, bool compact,
      double midH) {
    final sliderBlockH = midH < 112 ? 32.0 : 44.0;
    final coverSize = (midH - sliderBlockH - 4).clamp(20.0, 270.0).toDouble();
    final colW = math.max(coverSize, 92.0);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: colW,
          height: midH,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              _cover(song, p, coverSize, accent),
              const SizedBox(height: 4),
              SizedBox(
                width: math.max(coverSize, 92.0),
                child: _sliderBlock(p, accent, height: sliderBlockH),
              ),
            ],
          ),
        ),
        SizedBox(width: compact ? 18 : 28),
        Expanded(
          child: _titleAndLyrics(p, song, accent, compact),
        ),
      ],
    );
  }

  Widget _portraitMiddle(PlayerController p, Song song, Color accent,
      bool compact, double midH) {
    // Non-cover vertical budget: 6 + 44 + 4 + 44 + 4 + 62 = 164.
    const fixedNonCover = 164.0;
    final coverSize =
        (midH - fixedNonCover).clamp(56.0, 260.0).toDouble();
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Center(child: _cover(song, p, coverSize, accent)),
        const SizedBox(height: 6),
        SizedBox(
          height: 44,
          width: double.infinity,
          child: _sliderBlock(p, accent, height: 44),
        ),
        const SizedBox(height: 4),
        SizedBox(
          height: 44,
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(song.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 20,
                            height: 1.15,
                            fontWeight: FontWeight.w700,
                            color: Colors.white)),
                    Text(song.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13, height: 1.2, color: _muted)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _lyricToggleChip(accent),
            ],
          ),
        ),
        const SizedBox(height: 4),
        SizedBox(
          key: const Key('car_lyrics_box'),
          height: 62,
          width: double.infinity,
          child: _fixedLyrics(p, accent, compact),
        ),
      ],
    );
  }

  Widget _titleAndLyrics(
      PlayerController p, Song song, Color accent, bool compact) {
    return LayoutBuilder(
      builder: (context, c) {
        final maxH = c.maxHeight.isFinite ? c.maxHeight : 124.0;
        final tight = maxH < 124;
        final scale = tight ? (maxH / 124.0).clamp(0.3, 1.0) : 1.0;
        final titleH = 34 * scale;
        final artistH = 20 * scale;
        final gap1 = 2 * scale;
        final gap2 = 6 * scale;
        final lyricH = tight
            ? math.max(0.0, maxH - (titleH + artistH + gap1 + gap2) - 0.5)
            : 62.0;
        final chip = _lyricToggleChip(accent);
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: titleH,
              child: Row(
                children: [
                  Expanded(
                    child: Text(song.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: compact ? 21 : 27,
                            fontWeight: FontWeight.w700,
                            color: Colors.white)),
                  ),
                  SizedBox(width: tight ? 4 : 8),
                  if (tight)
                    FittedBox(fit: BoxFit.scaleDown, child: chip)
                  else
                    chip,
                ],
              ),
            ),
            SizedBox(height: gap1),
            SizedBox(
              height: artistH,
              child: Text(song.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: compact ? 14 : 16, color: _muted)),
            ),
            SizedBox(height: gap2),
            SizedBox(
              key: const Key('car_lyrics_box'),
              height: lyricH,
              width: double.infinity,
              child: _fixedLyrics(p, accent, compact),
            ),
          ],
        );
      },
    );
  }

  Widget _lyricToggleChip(Color accent) {
    return GestureDetector(
      key: const Key('car_lyric_toggle'),
      onTap: () => setState(() => _showLyrics = !_showLyrics),
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: _showLyrics ? accent.withValues(alpha: 0.18) : _card,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _showLyrics ? Icons.lyrics_rounded : Icons.lyrics_outlined,
              size: 16,
              color: _showLyrics ? accent : _muted,
            ),
            const SizedBox(width: 4),
            Text('歌词',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _showLyrics ? accent : _muted)),
          ],
        ),
      ),
    );
  }

  /// Fixed two-line height: never changes size across songs, lyric toggle, or
  /// compact heights (compact keeps both lines, just slightly smaller type).
  Widget _fixedLyrics(PlayerController p, Color accent, bool compact) {
    return StreamBuilder<Duration>(
      stream: p.positionStream,
      builder: (context, snap) {
        if (!_showLyrics) {
          return const Align(
            alignment: Alignment.centerLeft,
            child: Text('歌词已隐藏',
                style: TextStyle(fontSize: 15, color: _dim)),
          );
        }
        if (_lyrics.isEmpty) {
          return const Align(
            alignment: Alignment.centerLeft,
            child: Text('暂无歌词',
                style: TextStyle(fontSize: 15, color: _dim)),
          );
        }
        final pos = snap.data ?? p.player.position;
        final i = activeLyricIndex(_lyrics, pos);
        final current = i >= 0 ? _lyrics[i].text : _lyrics.first.text;
        final next = i + 1 < _lyrics.length ? _lyrics[i + 1].text : '';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(current,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: compact ? 17 : 19,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        color: accent)),
              ),
            ),
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(next,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: compact ? 15 : 17,
                        height: 1.2,
                        color: _dim)),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _cover(Song song, PlayerController p, double size, Color accent) {
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        children: [
          Positioned.fill(
            child: Artwork(
              url: song.cover,
              size: size,
              radius: 20,
              seed: song.name,
              artist: song.artist,
              source: song.sources.isNotEmpty ? song.sources.first : '',
              playing: p.playing,
            ),
          ),
          Positioned(
            top: 10,
            left: 10,
            child: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: const Color(0xB30E0F13),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                p.audioRunning
                    ? Icons.equalizer_rounded
                    : Icons.music_note_rounded,
                size: 15,
                color: p.audioRunning ? accent : Colors.white70,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sliderBlock(PlayerController p, Color accent,
      {required double height}) {
    return SizedBox(
      height: height,
      width: double.infinity,
      child: StreamBuilder<Duration>(
        stream: p.positionStream,
        builder: (context, snap) {
          final total = p.player.duration?.inMilliseconds ?? 0;
          final posMs = _dragValueMs ??
              (snap.data ?? p.player.position).inMilliseconds.toDouble();
          final maxMs = total > 0 ? total.toDouble() : 1.0;
          final value = posMs.clamp(0.0, maxMs).toDouble();
          final remaining =
              Duration(milliseconds: (maxMs - value).round().clamp(0, 86400000));
          return Row(
            children: [
              SizedBox(
                width: 38,
                child: Text(_fmt(Duration(milliseconds: value.round())),
                    maxLines: 1,
                    style: const TextStyle(fontSize: 12, color: _muted)),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 7),
                    overlayShape:
                        const RoundSliderOverlayShape(overlayRadius: 13),
                    activeTrackColor: accent,
                    inactiveTrackColor: Colors.white24,
                    thumbColor: accent,
                    overlayColor: accent.withValues(alpha: 0.2),
                  ),
                  child: Slider(
                    value: value,
                    max: maxMs,
                    onChanged: total > 0
                        ? (v) => setState(() => _dragValueMs = v)
                        : null,
                    onChangeEnd: (v) {
                      setState(() => _dragValueMs = null);
                      unawaited(
                          p.seek(Duration(milliseconds: v.round())));
                    },
                  ),
                ),
              ),
              SizedBox(
                width: 44,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text('-${_fmt(remaining)}',
                      maxLines: 1,
                      style: const TextStyle(fontSize: 12, color: _muted)),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  // ---- Bottom rows ----

  Widget _transportRow(PlayerController p, Song song, Color accent,
      Color onAccent, bool compact, double h) {
    final modeIcon = switch (p.mode) {
      PlayMode.sequential => Icons.format_list_numbered_rounded,
      PlayMode.listLoop => Icons.repeat_rounded,
      PlayMode.singleLoop => Icons.repeat_one_rounded,
      PlayMode.shuffle => Icons.shuffle_rounded,
    };
    return SizedBox(
      height: h,
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: GestureDetector(
                key: const Key('car_mode_button'),
                onTap: p.cycleMode,
                child: Container(
                  height: h,
                  decoration: BoxDecoration(
                      color: _card,
                      borderRadius: BorderRadius.circular(14)),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(modeIcon, size: 20, color: Colors.white),
                      const SizedBox(height: 2),
                      Padding(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 4),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(p.mode.label,
                              maxLines: 1,
                              style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: _muted)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: _plainIconButton(
                icon: Icons.skip_previous_rounded,
                size: compact ? 34 : 40,
                height: h,
                semanticLabel: '上一首',
                onTap: () => unawaited(p.previous()),
              ),
            ),
          ),
          Expanded(
            child: Center(
              child: GestureDetector(
                key: const Key('car_play_pause'),
                onTap: () => unawaited(p.toggle()),
                child: Container(
                  width: compact ? 50 : 58,
                  height: compact ? 50 : 58,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: accent,
                    boxShadow: [
                      BoxShadow(
                          color: accent.withValues(alpha: 0.3),
                          blurRadius: 18,
                          offset: const Offset(0, 4)),
                    ],
                  ),
                  child: p.loading && !p.audioRunning
                      ? Padding(
                          padding: const EdgeInsets.all(14),
                          child: CircularProgressIndicator(
                              strokeWidth: 3, color: onAccent),
                        )
                      : Icon(
                          p.audioRunning
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: compact ? 32 : 36,
                          color: onAccent,
                        ),
                ),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: _plainIconButton(
                icon: Icons.skip_next_rounded,
                size: compact ? 34 : 40,
                height: h,
                semanticLabel: '下一首',
                onTap: () => unawaited(p.next()),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: _LikeActionButton(
                  song: song, height: h, vertical: true),
            ),
          ),
        ],
      ),
    );
  }

  Widget _plainIconButton({
    required IconData icon,
    required double size,
    required double height,
    required String semanticLabel,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      label: semanticLabel,
      child: GestureDetector(
        onTap: onTap,
        child: SizedBox(
          height: height,
          width: double.infinity,
          child: Center(child: Icon(icon, size: size, color: Colors.white)),
        ),
      ),
    );
  }

  Widget _actionTray(Song song, bool compact, double btnH) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Row(
        children: [
          Expanded(
            child: _CarActionButton(
              icon: Icons.library_music_rounded,
              label: '选歌/歌单',
              semanticLabel: '选择播放内容',
              height: btnH,
              onTap: _openSourcePicker,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _CarActionButton(
              icon: Icons.playlist_add_rounded,
              label: '加歌单',
              semanticLabel: '添加到歌单',
              height: btnH,
              onTap: () => _openAddToPlaylist(song),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _DownloadActionButton(
              song: song,
              height: btnH,
              onToast: _toast,
            ),
          ),
        ],
      ),
    );
  }

  // ---- Empty state ----

  Widget _buildEmptyState(
      PlayerController p, Color accent, BoxConstraints c) {
    final wide = c.maxWidth > c.maxHeight;
    final buttons = [
      _EmptyBigButton(
        icon: Icons.play_circle_filled_rounded,
        label: '继续上次播放',
        accent: accent,
        onTap: () async {
          await p.resumeSaved();
          if (!mounted) return;
          setState(() => _sourceLabel = '继续上次');
        },
      ),
      _EmptyBigButton(
        icon: Icons.favorite_rounded,
        label: '播放我喜欢的',
        accent: accent,
        onTap: () async {
          final liked = context.read<LibraryStore>().liked;
          if (liked.isEmpty) {
            _toast('还没有喜欢的歌曲');
            return;
          }
          await p.playQueue(liked, 0);
          if (mounted) setState(() => _sourceLabel = '我喜欢的');
        },
      ),
      _EmptyBigButton(
        icon: Icons.auto_awesome_rounded,
        label: _roamBusy ? '加载中…' : '开始漫游',
        accent: accent,
        loading: _roamBusy,
        onTap: _roamBusy ? null : () => _startRoam(p),
      ),
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.directions_car_filled_rounded,
              size: wide ? 38 : 52, color: Colors.white24),
          const SizedBox(height: 8),
          const Text('没有正在播放的歌曲',
              style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: Colors.white)),
          SizedBox(height: wide ? 14 : 22),
          if (wide)
            Row(
              children: [
                for (var i = 0; i < buttons.length; i++) ...[
                  if (i > 0) const SizedBox(width: 14),
                  Expanded(
                      child: SizedBox(height: 84, child: buttons[i])),
                ],
              ],
            )
          else ...[
            for (var i = 0; i < buttons.length; i++) ...[
              if (i > 0) const SizedBox(height: 12),
              SizedBox(height: 70, width: double.infinity, child: buttons[i]),
            ],
          ],
          const SizedBox(height: 14),
          SizedBox(
            height: 46,
            width: 180,
            child: TextButton.icon(
              onPressed: _exitCar,
              icon: const Icon(Icons.arrow_back_rounded,
                  size: 20, color: _muted),
              label: const Text('返回',
                  style: TextStyle(fontSize: 18, color: _muted)),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _startRoam(PlayerController p) async {
    if (_roamBusy) return;
    setState(() => _roamBusy = true);
    try {
      final songs =
          await context.read<LibraryStore>().engine.roam(mode: 'mixed', limit: 40);
      if (!mounted) return;
      if (songs.isEmpty) {
        _toast('这里还没有足够的数据');
        return;
      }
      await p.playQueue(songs, 0);
      if (mounted) setState(() => _sourceLabel = '漫游');
    } catch (_) {
      if (mounted) _toast('漫游加载失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _roamBusy = false);
    }
  }

  // ---- Add to playlist (kept contract) ----

  Future<void> _openAddToPlaylist(Song song) async {
    final store = context.read<LibraryStore>();
    unawaited(store.refresh().catchError((_) {}));
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _bg,
      isScrollControlled: true,
      builder: (sheetContext) {
        final maxH = MediaQuery.of(sheetContext).size.height * 0.86;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 20, 22, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('添加到歌单',
                          style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                              decoration: TextDecoration.none)),
                      const SizedBox(height: 4),
                      Text('${song.name} · ${song.artist}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 16,
                              color: _muted,
                              decoration: TextDecoration.none)),
                    ],
                  ),
                ),
                Flexible(
                  child: AnimatedBuilder(
                    animation: store,
                    builder: (context, _) {
                      final list = store.playlists;
                      if (list.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(
                              horizontal: 22, vertical: 28),
                          child: Text('还没有歌单，点击下方新建一个',
                              style: TextStyle(
                                  fontSize: 19,
                                  color: _muted,
                                  decoration: TextDecoration.none)),
                        );
                      }
                      return ListView.builder(
                        shrinkWrap: true,
                        itemCount: list.length,
                        itemBuilder: (context, i) {
                          final pl = list[i];
                          return _addSheetRow(pl, song, sheetContext);
                        },
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
                  child: GestureDetector(
                    onTap: _addingToPlaylist
                        ? null
                        : () => _createAndAddToPlaylist(sheetContext, song),
                    child: Container(
                      height: 72,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.add_rounded, size: 28, color: _bg),
                          SizedBox(width: 8),
                          Text('新建歌单并添加',
                              style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                  color: _bg,
                                  decoration: TextDecoration.none)),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _addSheetRow(
      UserPlaylist pl, Song song, BuildContext sheetContext) {
    return InkWell(
      onTap: _addingToPlaylist
          ? null
          : () => _addToPlaylist(sheetContext, pl, song),
      child: Container(
        constraints: const BoxConstraints(minHeight: 76),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
        child: Row(
          children: [
            const Icon(Icons.queue_music_rounded,
                size: 28, color: Colors.white70),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(pl.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                          decoration: TextDecoration.none)),
                  Text('${pl.count} 首',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 15,
                          height: 1.2,
                          color: _dim,
                          decoration: TextDecoration.none)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            const Icon(Icons.add_circle_outline_rounded,
                size: 28, color: Colors.white70),
          ],
        ),
      ),
    );
  }

  Future<void> _addToPlaylist(
      BuildContext sheetContext, UserPlaylist pl, Song song) async {
    if (_addingToPlaylist) return;
    _addingToPlaylist = true;
    var ok = false;
    try {
      ok = await context.read<LibraryStore>().addSong(pl.id, song);
    } catch (_) {
      ok = false;
    } finally {
      _addingToPlaylist = false;
    }
    if (!mounted) return;
    if (sheetContext.mounted) Navigator.of(sheetContext).pop();
    _toast(ok ? '已添加到「${pl.name}」' : '添加失败，请重试');
  }

  Future<void> _createAndAddToPlaylist(
      BuildContext sheetContext, Song song) async {
    if (_addingToPlaylist) return;
    final store = context.read<LibraryStore>();
    final name = await showDialog<String>(
      context: sheetContext,
      builder: (_) => const _PlaylistNameDialog(),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    _addingToPlaylist = true;
    try {
      final created = await store.create(name.trim());
      final ok = await store.addSong(created.id, song);
      if (!mounted) return;
      if (sheetContext.mounted) Navigator.of(sheetContext).pop();
      _toast(ok ? '已创建「${created.name}」并添加' : '创建成功但添加失败');
    } catch (_) {
      if (!mounted) return;
      if (sheetContext.mounted) Navigator.of(sheetContext).pop();
      _toast('创建失败，请重试');
    } finally {
      _addingToPlaylist = false;
    }
  }

  // ---- Source picker dialog ----

  Future<List<Song>> _playlistSongs(String id) async {
    final store = context.read<LibraryStore>();
    final cached = store.playlistTracksCache[id];
    if (cached != null && cached.isNotEmpty) return cached;

    final raw = await store.engine.library();
    final list = raw['playlists'];
    if (list is List) {
      for (final entry in list) {
        if (entry is! Map) continue;
        if ((entry['id'] ?? '').toString() != id) continue;
        final tracks = entry['tracks'];
        if (tracks is List) {
          final songs = <Song>[
            for (final t in tracks)
              if (t is Map)
                Song.fromJson(Map<String, dynamic>.from(
                    t['song'] is Map ? t['song'] as Map : t)),
          ];
          if (songs.isNotEmpty) return songs;
        }
      }
    }
    try {
      return await store.engine.playlistTracks(id);
    } catch (_) {
      return const [];
    }
  }

  Future<void> _openSourcePicker() async {
    if (!mounted) return;
    unawaited(context
        .read<LibraryStore>()
        .refresh(silent: true)
        .catchError((_) {}));
    await showDialog<void>(
      context: context,
      builder: (dctx) => Dialog(
        backgroundColor: _bg,
        insetPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24)),
        child: _CarSourcePickerDialog(
          accent: Theme.of(context).colorScheme.primary,
          loadPlaylist: _playlistSongs,
          onSourceLabel: (label) {
            if (mounted) setState(() => _sourceLabel = label);
          },
          onToast: _toast,
        ),
      ),
    );
  }
}

// ---- Source picker dialog widget ----

class _CarSourcePickerDialog extends StatefulWidget {
  const _CarSourcePickerDialog({
    required this.accent,
    required this.loadPlaylist,
    required this.onSourceLabel,
    required this.onToast,
  });

  final Color accent;
  final Future<List<Song>> Function(String id) loadPlaylist;
  final ValueChanged<String> onSourceLabel;
  final ValueChanged<String> onToast;

  @override
  State<_CarSourcePickerDialog> createState() =>
      _CarSourcePickerDialogState();
}

class _CarSourcePickerDialogState extends State<_CarSourcePickerDialog> {
  bool _loading = false;
  bool _creating = false;
  UserPlaylist? _openPlaylist;
  List<Song> _tracks = const [];

  Future<void> _playSource(String kind) async {
    if (_loading) return;
    final p = context.read<PlayerController>();
    final store = context.read<LibraryStore>();
    setState(() => _loading = true);
    try {
      List<Song> songs = const [];
      var label = '当前播放';
      switch (kind) {
        case 'resume':
          await p.resumeSaved();
          if (mounted) {
            widget.onSourceLabel('继续上次');
            Navigator.of(context).pop();
          }
          return;
        case 'liked':
          songs = store.liked;
          label = '我喜欢的';
          break;
        case 'recent':
          songs = store.recent;
          label = '最近播放';
          break;
        case 'roam':
          songs = await store.engine.roam(mode: 'mixed', limit: 40);
          label = '漫游';
          break;
      }
      if (!mounted) return;
      if (songs.isEmpty) {
        widget.onToast('这里还没有歌曲');
        return;
      }
      await p.playQueue(songs, 0);
      if (!mounted) return;
      widget.onSourceLabel(label);
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) widget.onToast('切换失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<List<Song>> _songsForPlaylist(UserPlaylist pl) =>
      widget.loadPlaylist(pl.id);

  Future<void> _playWholePlaylist(UserPlaylist pl) async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final songs = await _songsForPlaylist(pl);
      if (!mounted) return;
      if (songs.isEmpty) {
        widget.onToast('歌单里还没有歌曲');
        return;
      }
      await context.read<PlayerController>().playQueue(songs, 0);
      if (!mounted) return;
      widget.onSourceLabel(pl.name);
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) widget.onToast('歌单加载失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openPlaylistSongs(UserPlaylist pl) async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final songs = await _songsForPlaylist(pl);
      if (!mounted) return;
      setState(() {
        _openPlaylist = pl;
        _tracks = songs;
      });
    } catch (_) {
      if (mounted) widget.onToast('歌单加载失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _playIndex(int index) async {
    if (_loading || index < 0 || index >= _tracks.length) return;
    setState(() => _loading = true);
    try {
      await context.read<PlayerController>().playQueue(_tracks, index);
      if (!mounted) return;
      widget.onSourceLabel(_openPlaylist?.name ?? '当前播放');
      Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _nextQuickPlaylistName(LibraryStore store) {
    const base = '车载歌单';
    final names = store.playlists.map((e) => e.name).toSet();
    if (!names.contains(base)) return base;
    var n = 2;
    while (names.contains('$base $n')) {
      n++;
    }
    return '$base $n';
  }

  Future<void> _createPlaylist({String? customName}) async {
    if (_creating) return;
    final store = context.read<LibraryStore>();
    final current = context.read<PlayerController>().currentSong;
    setState(() => _creating = true);
    try {
      final name = customName ?? _nextQuickPlaylistName(store);
      final created = await store.create(name);
      if (current != null) {
        await store.addSong(created.id, current);
      }
      if (!mounted) return;
      widget.onToast(current != null
          ? '已创建「${created.name}」并加入当前歌曲'
          : '已创建「${created.name}」');
    } catch (_) {
      if (mounted) widget.onToast('创建歌单失败，请重试');
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _customCreateDialog() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const _PlaylistNameDialog(),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    await _createPlaylist(customName: name.trim());
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LibraryStore>();
    final size = MediaQuery.of(context).size;
    final w = math.min(size.width - 32, 920).toDouble();
    final h = math.min(size.height - 28, 680).toDouble();
    final accent = widget.accent;
    final openPl = _openPlaylist;

    return SizedBox(
      width: w,
      height: h,
      child: Stack(
        children: [
          Column(
            children: [
              SizedBox(
                height: 62,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(openPl == null ? '选择播放内容' : openPl.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                                color: Colors.white)),
                      ),
                      const SizedBox(width: 10),
                      if (openPl != null) ...[
                        SizedBox(
                          height: 46,
                          child: OutlinedButton.icon(
                            onPressed: _loading
                                ? null
                                : () => setState(() =>
                                    _openPlaylist = null),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              side: const BorderSide(color: Colors.white24),
                            ),
                            icon: const Icon(Icons.arrow_back_rounded,
                                size: 20),
                            label: const Text('返回歌单',
                                style: TextStyle(fontSize: 15)),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      SizedBox(
                        height: 46,
                        width: 96,
                        child: FilledButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('关闭',
                              style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
              Expanded(
                child: openPl == null
                    ? _sourceHome(store, accent)
                    : _trackPicker(openPl),
              ),
              if (openPl == null)
                Padding(
                  padding:
                      const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 54,
                          child: FilledButton.icon(
                            key: const Key('car_quick_create_playlist'),
                            onPressed: _creating || _loading
                                ? null
                                : () => _createPlaylist(),
                            icon: _creating
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2.5,
                                        color: Colors.white))
                                : const Icon(Icons.add_rounded, size: 22),
                            label: const Text('新建歌单',
                                style: TextStyle(fontSize: 17)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        height: 54,
                        child: OutlinedButton(
                          onPressed: _creating || _loading
                              ? null
                              : _customCreateDialog,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _muted,
                            side: const BorderSide(color: Colors.white24),
                          ),
                          child: const Text('自定义名称…',
                              style: TextStyle(fontSize: 15)),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          if (_loading)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black54,
                child: Center(
                  child: CircularProgressIndicator(color: accent),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _sourceHome(LibraryStore store, Color accent) {
    final topCards = [
      ('继续上次', Icons.history_rounded, 'resume'),
      ('我喜欢', Icons.favorite_rounded, 'liked'),
      ('最近播放', Icons.schedule_rounded, 'recent'),
      ('漫游', Icons.auto_awesome_rounded, 'roam'),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 76,
            child: Row(
              children: [
                for (var i = 0; i < topCards.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: GestureDetector(
                      onTap: _loading ? null : () => _playSource(topCards[i].$3),
                      child: Container(
                        decoration: BoxDecoration(
                          color: _cardHi,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                              color: accent.withValues(alpha: 0.2)),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(topCards[i].$2, size: 24, color: accent),
                            const SizedBox(height: 5),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 4),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(topCards[i].$1,
                                    maxLines: 1,
                                    style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white)),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              const Text('我的歌单',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: Colors.white)),
              const SizedBox(width: 8),
              Text('点卡片播放整单，点「选曲」挑第几首',
                  style: TextStyle(
                      fontSize: 12,
                      color: Colors.white.withValues(alpha: 0.5))),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: store.playlists.isEmpty
                ? const Center(
                    child: Text('还没有歌单，可点击下方「新建歌单」一键创建',
                        style: TextStyle(fontSize: 15, color: _muted)))
                : GridView.builder(
                    padding: const EdgeInsets.only(bottom: 8),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      mainAxisExtent: 88,
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 10,
                    ),
                    itemCount: store.playlists.length,
                    itemBuilder: (context, i) {
                      final pl = store.playlists[i];
                      return Container(
                        decoration: BoxDecoration(
                          color: _card,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: InkWell(
                                borderRadius: BorderRadius.circular(16),
                                onTap: _loading
                                    ? null
                                    : () => _playWholePlaylist(pl),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 10),
                                  child: Row(
                                    children: [
                                      Icon(Icons.queue_music_rounded,
                                          size: 24, color: accent),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Text(pl.name,
                                                maxLines: 1,
                                                overflow:
                                                    TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontSize: 17,
                                                    fontWeight:
                                                        FontWeight.w700,
                                                    color: Colors.white)),
                                            Text('${pl.count} 首 · 播放整单',
                                                maxLines: 1,
                                                overflow:
                                                    TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontSize: 12,
                                                    color: _muted)),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(right: 10),
                              child: InkWell(
                                onTap: _loading
                                    ? null
                                    : () => _openPlaylistSongs(pl),
                                child: Container(
                                  height: 44,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12),
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.18),
                                    borderRadius:
                                        BorderRadius.circular(12),
                                  ),
                                  alignment: Alignment.center,
                                  child: Text('选曲',
                                      style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w700,
                                          color: accent)),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _trackPicker(UserPlaylist pl) {
    if (_tracks.isEmpty) {
      return const Center(
        child: Text('歌单里还没有歌曲',
            style: TextStyle(fontSize: 20, color: _muted)),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      itemCount: _tracks.length,
      itemBuilder: (context, i) {
        final s = _tracks[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: _loading ? null : () => _playIndex(i),
            child: Container(
              height: 68,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: _card,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 36,
                    child: Text('${i + 1}',
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: widget.accent)),
                  ),
                  Expanded(
                    child: Text('${s.name}  ·  ${s.artist}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w600,
                            color: Colors.white)),
                  ),
                  const Icon(Icons.play_arrow_rounded,
                      size: 28, color: Colors.white70),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _EmptyBigButton extends StatelessWidget {
  const _EmptyBigButton({
    required this.icon,
    required this.label,
    required this.accent,
    required this.onTap,
    this.loading = false,
  });

  final IconData icon;
  final String label;
  final Color accent;
  final VoidCallback? onTap;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _card,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          height: 70,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: accent.withValues(alpha: 0.28)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (loading)
                SizedBox(
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(
                      strokeWidth: 3, color: accent),
                )
              else
                Icon(icon, size: 30, color: accent),
              const SizedBox(width: 12),
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: Colors.white)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CarActionButton extends StatelessWidget {
  const _CarActionButton({
    required this.icon,
    required this.label,
    required this.semanticLabel,
    required this.onTap,
    required this.height,
    this.loading = false,
  });

  final IconData icon;
  final String label;
  final String semanticLabel;
  final VoidCallback? onTap;
  final double height;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            color: _cardHi,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (loading)
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                      strokeWidth: 2.5, color: Colors.white),
                )
              else
                Icon(icon, size: 20, color: Colors.white),
              const SizedBox(width: 5),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(label,
                      maxLines: 1,
                      style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                          decoration: TextDecoration.none)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LikeActionButton extends StatefulWidget {
  const _LikeActionButton({
    required this.song,
    required this.height,
    this.vertical = false,
  });

  final Song song;
  final double height;
  final bool vertical;

  @override
  State<_LikeActionButton> createState() => _LikeActionButtonState();
}

class _LikeActionButtonState extends State<_LikeActionButton> {
  bool _busy = false;

  Future<void> _toggle() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await context.read<LibraryStore>().toggleLike(widget.song);
    } catch (_) {
      // Keep last confirmed state; tapping again retries.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final liked = context.watch<LibraryStore>().isLiked(widget.song);
    final label = liked ? '已喜欢' : '喜欢';
    final icon =
        liked ? Icons.favorite_rounded : Icons.favorite_border_rounded;
    final iconColor = liked ? _likeRed : Colors.white;

    if (widget.vertical) {
      return Semantics(
        button: true,
        label: liked ? '取消喜欢' : '喜欢',
        child: GestureDetector(
          onTap: _busy ? null : _toggle,
          child: Container(
            height: widget.height,
            decoration: BoxDecoration(
              color: liked
                  ? _likeRed.withValues(alpha: 0.16)
                  : _card,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 22, color: iconColor),
                const SizedBox(height: 1),
                Text(label,
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: liked ? _likeRed : _muted)),
              ],
            ),
          ),
        ),
      );
    }

    return _CarActionButton(
      icon: icon,
      label: label,
      semanticLabel: liked ? '取消喜欢' : '喜欢',
      height: widget.height,
      onTap: _busy ? null : _toggle,
    );
  }
}

class _DownloadActionButton extends StatefulWidget {
  const _DownloadActionButton({
    required this.song,
    required this.height,
    required this.onToast,
  });

  final Song song;
  final double height;
  final ValueChanged<String> onToast;

  @override
  State<_DownloadActionButton> createState() =>
      _DownloadActionButtonState();
}

class _DownloadActionButtonState extends State<_DownloadActionButton> {
  bool _busy = false;

  Future<void> _download() async {
    if (_busy) return;
    final embedLyric = context.read<SettingsStore>().downloadLyric;
    final engine = context.read<LibraryStore>().engine;
    setState(() => _busy = true);
    var message = '下载失败，请重试';
    try {
      final res =
          await engine.download(widget.song, embedLyric: embedLyric);
      if (res.ok) {
        message = res.skipped
            ? '这首歌已在本地'
            : (res.sizeText.isEmpty ? '已下载' : '已下载 ${res.sizeText}');
      }
    } catch (_) {
      message = '下载失败，请重试';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    widget.onToast(message);
  }

  @override
  Widget build(BuildContext context) {
    return _CarActionButton(
      icon: Icons.download_rounded,
      label: _busy ? '下载中' : '下载',
      semanticLabel: _busy ? '正在下载当前歌曲' : '下载当前歌曲',
      height: widget.height,
      loading: _busy,
      onTap: _busy ? null : _download,
    );
  }
}

class _PlaylistNameDialog extends StatefulWidget {
  const _PlaylistNameDialog();

  @override
  State<_PlaylistNameDialog> createState() => _PlaylistNameDialogState();
}

class _PlaylistNameDialogState extends State<_PlaylistNameDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _controller.text.trim();
    if (v.isEmpty) return;
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    final canSubmit = _controller.text.trim().isNotEmpty;
    return AlertDialog(
      backgroundColor: _card,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22)),
      titlePadding: const EdgeInsets.fromLTRB(26, 24, 26, 12),
      contentPadding: const EdgeInsets.fromLTRB(26, 0, 26, 8),
      actionsPadding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      title: const Text('新建歌单',
          style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              color: Colors.white)),
      content: SizedBox(
        width: 420,
        child: TextField(
          controller: _controller,
          autofocus: true,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
          textInputAction: TextInputAction.done,
          style: const TextStyle(fontSize: 24, color: Colors.white),
          cursorColor: Colors.white,
          decoration: InputDecoration(
            hintText: '输入歌单名称',
            hintStyle: const TextStyle(fontSize: 22, color: _dim),
            filled: true,
            fillColor: Colors.white.withValues(alpha: 0.08),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ),
      actions: [
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 60,
                child: TextButton(
                  style: TextButton.styleFrom(
                    backgroundColor: Colors.white.withValues(alpha: 0.10),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消',
                      style:
                          TextStyle(fontSize: 20, color: Colors.white)),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: SizedBox(
                height: 60,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: _bg,
                    disabledBackgroundColor:
                        Colors.white.withValues(alpha: 0.16),
                    disabledForegroundColor: Colors.white38,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: canSubmit ? _submit : null,
                  child: const Text('创建',
                      style: TextStyle(
                          fontSize: 20, fontWeight: FontWeight.w700)),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
