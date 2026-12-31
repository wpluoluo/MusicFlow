import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:musicflow_app/ui/widgets/window_title_bar.dart';

void main() {
  Future<void> pumpBar(WidgetTester tester, double width) async {
    tester.view.physicalSize = Size(width, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: const [
              WindowTitleBar(),
              Expanded(child: SizedBox.shrink()),
            ],
          ),
        ),
      ),
    );
  }

  testWidgets('window buttons stay at top-right corner across desktop widths',
      (tester) async {
    for (final w in <double>[1440, 1280, 1080, 980]) {
      await pumpBar(tester, w);
      expect(tester.takeException(), isNull);

      final minX = tester.getCenter(find.byIcon(Icons.remove_rounded)).dx;
      final maxX =
          tester.getCenter(find.byIcon(Icons.crop_square_rounded)).dx;
      final closeX = tester.getCenter(find.byIcon(Icons.close_rounded)).dx;

      expect(minX < maxX && maxX < closeX, isTrue,
          reason: 'min/max/close order broken at width $w');
      // Close button sits flush to the right edge (center ~ width - 28).
      expect(closeX, greaterThan(w - 40),
          reason: 'close button drifted away from right edge at width $w: $closeX');
      expect(minX, greaterThan(w - 180),
          reason: 'minimize button drifted toward center at width $w: $minX');
    }
  });
}
