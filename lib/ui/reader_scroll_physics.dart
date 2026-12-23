// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'package:flutter/widgets.dart';

/// Lets the page glide past a bottom margin that is larger than the top one.
///
/// pdfrx 3.8.1 works out where scrolling ends from the top margin alone, so
/// the last lines would stop behind the taller bottom bar. The top margin in
/// pixels is `-minScrollExtent`, which gives the missing distance at any zoom.
/// [parent] provides the actual feel of the scrolling.
class UnevenMarginScrollPhysics extends ScrollPhysics {
  const UnevenMarginScrollPhysics({
    required this.bottomToTop,
    required ScrollPhysics super.parent,
  });

  /// The bottom margin divided by the top margin.
  final double bottomToTop;

  @override
  UnevenMarginScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      UnevenMarginScrollPhysics(
        bottomToTop: bottomToTop,
        parent: buildParent(ancestor)!,
      );

  ScrollMetrics _corrected(ScrollMetrics position) {
    final min = position.minScrollExtent, max = position.maxScrollExtent;
    // Nothing to scroll, or no margin.
    if (position.axis != Axis.vertical || min >= 0 || max <= min) {
      return position;
    }
    return position.copyWith(maxScrollExtent: max - min * (bottomToTop - 1));
  }

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) =>
      super.applyPhysicsToUserOffset(_corrected(position), offset);

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) =>
      super.applyBoundaryConditions(_corrected(position), value);

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) => super.createBallisticSimulation(_corrected(position), velocity);

  @override
  bool operator ==(Object other) =>
      other is UnevenMarginScrollPhysics &&
      other.bottomToTop == bottomToTop &&
      other.parent == parent;

  @override
  int get hashCode => Object.hash(bottomToTop, parent);
}
