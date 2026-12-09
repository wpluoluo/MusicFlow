import 'package:flutter/material.dart';

import '../responsive.dart';
import 'desktop_shell.dart';
import 'mobile_shell.dart';

/// Picks the shell for the current form factor.
///
/// Desktop and mobile are separate widget trees rather than one layout with
/// breakpoints: pointer/keyboard navigation, information density and player
/// placement differ enough that sharing a shell hurt both.
class RootShell extends StatelessWidget {
  const RootShell({super.key});

  @override
  Widget build(BuildContext context) {
    return isDesktopLayout(context) ? const DesktopShell() : const MobileShell();
  }
}
