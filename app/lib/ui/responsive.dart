import 'package:flutter/material.dart';

/// Layout classes. Phones get touch-first chrome; desktop gets a persistent
/// store rail and a two-pane player, because pointer and keyboard navigation
/// behave differently from a thumb.
enum FormFactor { compact, medium, expanded }

/// Below this height a desktop-style layout does not fit.
///
/// A phone turned sideways is wide (800px and more) but only around 360-430px
/// tall. Comparing width alone therefore promoted it to the desktop shell, which
/// drew a text sidebar and a centre-floating player over the content — desktop
/// chrome on a device held in two hands. Height is what separates the two.
const double _desktopMinHeight = 520;

FormFactor formFactorOf(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  // Too short for desktop chrome: treat it as a phone whatever its width.
  if (size.height < _desktopMinHeight) return FormFactor.compact;
  if (size.width < 720) return FormFactor.compact;
  if (size.width < 1100) return FormFactor.medium;
  return FormFactor.expanded;
}

bool isDesktopLayout(BuildContext context) =>
    formFactorOf(context) != FormFactor.compact;

/// Content max width so text lines stay readable on wide monitors.
double contentMaxWidth(BuildContext context) => switch (formFactorOf(context)) {
      FormFactor.compact => double.infinity,
      FormFactor.medium => 760,
      FormFactor.expanded => 1040,
    };

/// Horizontal padding that grows with the viewport.
double pagePadding(BuildContext context) => switch (formFactorOf(context)) {
      FormFactor.compact => 16,
      FormFactor.medium => 24,
      FormFactor.expanded => 32,
    };
