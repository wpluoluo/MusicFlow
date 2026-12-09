import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/player_controller.dart';

/// Desktop keyboard shortcuts, wrapped around the whole app.
///
/// A desktop music player is expected to respond to the space bar and media
/// keys without the user reaching for the mouse. Shortcuts are ignored while
/// a text field has focus so typing a search query never toggles playback.
class PlayerShortcuts extends StatelessWidget {
  const PlayerShortcuts({super.key, required this.child});
  final Widget child;

  bool _isTyping(BuildContext context) {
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

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): () {
          if (!_isTyping(context)) player.toggle();
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight, control: true):
            player.next,
        const SingleActivator(LogicalKeyboardKey.arrowLeft, control: true):
            player.previous,
        const SingleActivator(LogicalKeyboardKey.arrowUp, control: true): () {
          final v = (player.player.volume + 0.1).clamp(0.0, 1.0);
          player.setVolume(v);
        },
        const SingleActivator(LogicalKeyboardKey.arrowDown, control: true): () {
          final v = (player.player.volume - 0.1).clamp(0.0, 1.0);
          player.setVolume(v);
        },
        const SingleActivator(LogicalKeyboardKey.keyM): () {
          if (!_isTyping(context)) {
            player.setVolume(player.player.volume > 0 ? 0 : 1);
          }
        },
      },
      child: Focus(autofocus: true, child: child),
    );
  }
}