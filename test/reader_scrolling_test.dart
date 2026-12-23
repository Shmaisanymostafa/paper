import 'package:cave_paper/ui/reader_scroll_handle.dart';
import 'package:cave_paper/ui/reader_scroll_physics.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart' show FixedOverscrollPhysics;

void main() {
  test('the handle position stays inside its track', () {
    double at(double top) => scrollFraction(top: top, start: -50, end: 950);
    expect(at(-50), 0);
    expect(at(450), 0.5);
    expect(at(950), 1);
    expect(at(-200), 0);
    expect(at(2000), 1);
    expect(scrollFraction(top: 5, start: 0, end: 0), 0);
  });

  test('a glide ends below the taller bottom bar at any zoom', () {
    const physics = UnevenMarginScrollPhysics(
      bottomToTop: 2,
      parent: FixedOverscrollPhysics(),
    );
    ScrollMetrics metrics(double pixels, double zoom) => FixedScrollMetrics(
      minScrollExtent: -56 * zoom,
      maxScrollExtent: 1000 * zoom,
      pixels: pixels,
      viewportDimension: 800,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1,
    );
    for (final zoom in [1.0, 3.0]) {
      final glide = physics.createBallisticSimulation(
        metrics(900 * zoom, zoom),
        8000,
      )!;
      var time = 0.0;
      while (!glide.isDone(time) && time < 10) {
        glide.x(time += 1 / 60);
      }
      expect(glide.x(time), closeTo(1056 * zoom, 1));
      // Resting in the extra room is not out of range.
      expect(
        physics.createBallisticSimulation(metrics(1040 * zoom, zoom), 0),
        isNull,
      );
    }
  });
}
