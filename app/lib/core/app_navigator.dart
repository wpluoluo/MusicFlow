import 'package:flutter/widgets.dart';

/// Root navigator key so overlays, bluetooth prompts and global shortcuts can
/// reach the app's Navigator from above `MaterialApp.builder`.
final GlobalKey<NavigatorState> rootNavigatorKey =
    GlobalKey<NavigatorState>(debugLabel: 'musicflowRootNavigator');
