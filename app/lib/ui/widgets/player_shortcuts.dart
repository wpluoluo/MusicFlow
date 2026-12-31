import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/desktop_nav.dart';
import '../../core/player_controller.dart';

/// App-wide keyboard shortcut host. Should be placed inside `MaterialApp`'s
/// home tree (where Navigator and providers are both reachable) or use
/// [rootNavigatorKey] to find pushed routes.
class PlayerShortcuts extends StatelessWidget {
  const PlayerShortcuts({
    super.key,
    required this.child,
    this.rootNavigatorKey,
  });

  final Widget child;
  final GlobalKey<NavigatorState>? rootNavigatorKey;

  bool _isTyping() {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null) return false;
    final ctx = focus.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();

    void toggleOrSkip(bool isNext) {
      if (_isTyping()) return; // keep Ctrl+Left/Right cursor movement in inputs
      if (isNext) {
        player.next();
      } else {
        player.previous();
      }
    }

    void handleEsc() {
      if (_isTyping()) {
        FocusManager.instance.primaryFocus?.unfocus();
        return;
      }
      final navigator = rootNavigatorKey?.currentState;
      DesktopNav? dnav;
      try {
        dnav = context.read<DesktopNav>();
      } catch (_) {}
      if (navigator != null && navigator.canPop()) {
        navigator.pop();
      } else if (dnav != null && dnav.canGoBack) {
        dnav.back();
      }
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): () {
          if (!_isTyping()) player.toggle();
        },
        const SingleActivator(LogicalKeyboardKey.mediaPlayPause): player.toggle,
        const SingleActivator(LogicalKeyboardKey.mediaTrackNext): player.next,
        const SingleActivator(LogicalKeyboardKey.mediaTrackPrevious):
            player.previous,
        const SingleActivator(LogicalKeyboardKey.arrowRight, control: true): () =>
            toggleOrSkip(true),
        const SingleActivator(LogicalKeyboardKey.arrowLeft, control: true): () =>
            toggleOrSkip(false),
        const SingleActivator(LogicalKeyboardKey.arrowUp, control: true): () {
          player.setVolume((player.volume + 0.1).clamp(0.0, 1.0));
        },
        const SingleActivator(LogicalKeyboardKey.arrowDown, control: true): () {
          player.setVolume((player.volume - 0.1).clamp(0.0, 1.0));
        },
        const SingleActivator(LogicalKeyboardKey.keyM): () {
          if (!_isTyping()) player.toggleMute();
        },
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
          try {
            context.read<DesktopNav>().searchFocusNode.requestFocus();
          } catch (_) {}
        },
        const SingleActivator(LogicalKeyboardKey.escape): handleEsc,
      },
      child: Focus(autofocus: true, child: child),
    );
  }
}
