import 'package:flutter/material.dart';

/// Wraps a button and reports its own global rect when tapped.
///
/// Anchoring a popup needs the button's exact rectangle. A Builder's context
/// resolves to the enclosing render object (often the whole row), and a page
/// context resolves to the entire screen, which is why menus used to appear far
/// from the control that opened them. Measuring the render box here is the only
/// reliable source of truth.
class AnchoredButton extends StatelessWidget {
  const AnchoredButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.tooltip,
    this.padding = EdgeInsets.zero,
  });

  final void Function(Rect anchorRect) onPressed;
  final Widget child;
  final String? tooltip;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    Widget button = Builder(
      builder: (ctx) => InkResponse(
        onTap: () => onPressed(_rectOf(ctx)),
        radius: 18,
        child: Padding(padding: padding, child: child),
      ),
    );
    if (tooltip != null) button = Tooltip(message: tooltip!, child: button);
    return button;
  }

  /// Global rect of the widget that owns [ctx].
  static Rect _rectOf(BuildContext ctx) {
    final box = ctx.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      return box.localToGlobal(Offset.zero) & box.size;
    }
    // Fallback: centre of the screen so the menu is at least reachable.
    final size = MediaQuery.sizeOf(ctx);
    return Rect.fromCenter(
      center: Offset(size.width / 2, size.height / 2),
      width: 24,
      height: 24,
    );
  }
}