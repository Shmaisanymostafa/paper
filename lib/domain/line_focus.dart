// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:math' as math;

import 'page_marks.dart';

/// How much of the page's light the dimming takes away.
const minLineDimness = 0.3, maxLineDimness = 0.9;

/// Black barely shows over dark pages, so they start darker.
const defaultLineDimness = 0.6, defaultDarkLineDimness = 0.75;

bool isLineDimness(Object? value) =>
    value is num && value >= minLineDimness && value <= maxLineDimness;

/// How many lines stay clear at once.
bool isLineCount(Object? value) => value == 1 || value == 3;

/// One line to read, in points from the top left of the page as shown.
class FocusLine {
  const FocusLine(this.box, this.clear);

  /// Around the text itself.
  final PageBox box;

  /// The part of the page left undimmed: the whole width of the column.
  final PageBox clear;

  double get middle => box.top + box.height / 2;
}

/// What line focus knows about one page.
class PageLines {
  const PageLines({
    required this.width,
    required this.height,
    required this.lines,
    this.plain = false,
    this.slope = 0,
  });

  /// The page size the lines were measured on.
  final double width, height;

  /// In reading order. Empty for a blank page.
  final List<FocusLine> lines;

  /// True when no text was found and [lines] are only even steps down the page.
  final bool plain;

  /// How far lines fall for each point to the right, on a crooked scan. Boxes
  /// are placed around the middle of each tilted line.
  final double slope;

  /// Even steps for a page where no lines can be found, such as a photo.
  factory PageLines.steps(double width, double height) {
    const count = 36;
    final step = height / count;
    return PageLines(
      width: width,
      height: height,
      plain: true,
      lines: [
        for (var i = 0; i < count; i++)
          FocusLine(
            PageBox(0, step * i, width, step),
            PageBox(0, step * i, width, step),
          ),
      ],
    );
  }

  /// Puts [pieces] of text, such as words, together into lines.
  factory PageLines.fromPieces(
    List<PageBox> pieces, {
    required double width,
    required double height,
    bool rtl = false,
    double slope = 0,
  }) => PageLines(
    width: width,
    height: height,
    slope: slope,
    lines: _focusLines(pieces, width, height, rtl),
  );

  /// The clear area around line [index], with its neighbours when [count] is 3.
  /// Neighbours in another column or far away stay dimmed.
  PageBox clearArea(int index, int count) {
    var area = lines[index].clear;
    if (count < 3) return area;
    for (final step in [-1, 1]) {
      final other = index + step;
      if (other < 0 || other >= lines.length) continue;
      final a = lines[index], b = lines[other];
      final gap = _gapBetween(a.box, b.box);
      final sameWay = step < 0 ? b.middle < a.middle : b.middle > a.middle;
      if (sameWay &&
          gap < math.max(a.box.height, b.box.height) * 2.5 &&
          _shared(a.clear, b.clear) > 0) {
        area = _union(area, b.clear);
      }
    }
    return area;
  }
}

double _gapBetween(PageBox a, PageBox b) =>
    math.max(a.top, b.top) - math.min(a.bottom, b.bottom);

double _shared(PageBox a, PageBox b) =>
    math.min(a.right, b.right) - math.max(a.left, b.left);

PageBox _union(PageBox a, PageBox b) {
  final left = math.min(a.left, b.left), top = math.min(a.top, b.top);
  return PageBox(
    left,
    top,
    math.max(a.right, b.right) - left,
    math.max(a.bottom, b.bottom) - top,
  );
}

double _middleOf(List<double> values) => (values..sort())[values.length ~/ 2];

/// Whether two boxes sit on the same line of text.
bool _level(PageBox a, PageBox b) =>
    -_gapBetween(a, b) > math.min(a.height, b.height) * 0.5;

List<FocusLine> _focusLines(
  List<PageBox> pieces,
  double width,
  double height,
  bool rtl,
) {
  final valid = [
    for (final p in pieces)
      if (p.isValid &&
          p.right > 0 &&
          p.bottom > 0 &&
          p.left < width &&
          p.top < height)
        p,
  ];
  if (valid.isEmpty) return const [];
  final size = _middleOf([for (final p in valid) p.height]);
  // A large first letter or a sideways note stands beside several lines. It
  // would join them into one, and is not a line to stop at.
  bool besideLines(PageBox p) =>
      p.height > size * 1.8 &&
      p.width < p.height * 1.5 &&
      valid
              .where(
                (o) =>
                    o.height * 1.8 < p.height &&
                    o.top + o.height / 2 > p.top &&
                    o.top + o.height / 2 < p.bottom,
              )
              .length >
          1;
  final words = [
    for (final p in valid)
      if (!besideLines(p)) p,
  ]..sort((a, b) => a.left.compareTo(b.left));

  // Words close together, whatever order the PDF lists them in.
  final parts = <PageBox>[];
  for (final word in words) {
    var best = -1;
    var bestShare = 0.0;
    for (final (i, part) in parts.indexed) {
      if (!_level(part, word)) continue;
      if (word.left - part.right > math.max(part.height, word.height) * 0.9) {
        continue;
      }
      final share =
          -_gapBetween(part, word) / math.min(part.height, word.height);
      if (share > bestShare) {
        best = i;
        bestShare = share;
      }
    }
    best < 0 ? parts.add(word) : parts[best] = _union(parts[best], word);
  }

  // Parts further apart are one line too, as in a table of contents, unless
  // the space between two columns lies there.
  final gutters = _findGutters(parts);
  bool apart(PageBox a, PageBox b) {
    final from = math.min(a.right, b.right), to = math.max(a.left, b.left);
    return gutters.any((x) => x > from && x < to);
  }

  for (var i = 0; i < parts.length; i++) {
    for (var j = i + 1; j < parts.length; j++) {
      if (!_level(parts[i], parts[j]) || apart(parts[i], parts[j])) continue;
      parts[i] = _union(parts[i], parts[j]);
      parts.removeAt(j);
      j = i;
    }
  }
  final boxes = _inReadingOrder(
    [
      for (final p in parts)
        // Specks and stray marks.
        if (p.height > size * 0.35 || p.width > size * 3) p,
    ],
    gutters,
    rtl,
  );

  return [
    for (final box in boxes)
      FocusLine(box, _clearAround(box, boxes, gutters, width, height)),
  ];
}

/// Reads down one column before the next. Lines across several columns, such as
/// a title, come after everything above them.
List<PageBox> _inReadingOrder(
  List<PageBox> boxes,
  List<double> gutters,
  bool rtl,
) {
  double middle(PageBox b) => b.top + b.height / 2;
  final ordered = <PageBox>[];
  final columns = List.generate(gutters.length + 1, (_) => <PageBox>[]);
  void finishColumns() {
    for (final column in rtl ? columns.reversed : columns) {
      ordered.addAll(column);
      column.clear();
    }
  }

  for (final box in boxes..sort((a, b) => middle(a).compareTo(middle(b)))) {
    final first = gutters.where((x) => x <= box.left).length;
    final last = gutters.where((x) => x < box.right).length;
    if (first == last) {
      columns[first].add(box);
    } else {
      finishColumns();
      ordered.add(box);
    }
  }
  finishColumns();
  return ordered;
}

PageBox _clearAround(
  PageBox box,
  List<PageBox> all,
  List<double> gutters,
  double width,
  double height,
) {
  // A line across several columns, such as a title, clears the full width.
  final crossing = gutters.any((x) => x > box.left && x < box.right);
  var left = 0.0, right = width;
  if (!crossing) {
    for (final x in gutters) {
      if (x <= box.left) left = math.max(left, x);
      if (x >= box.right) right = math.min(right, x);
    }
  }
  // A little space, but not into the lines above and below.
  var above = box.height * 0.3, below = above;
  for (final other in all) {
    if (identical(other, box) || other.right <= left || other.left >= right) {
      continue;
    }
    final up = box.top - other.bottom, down = other.top - box.bottom;
    if (other.top < box.top) above = math.min(above, math.max(0, up * 0.6));
    if (other.top > box.top) below = math.min(below, math.max(0, down * 0.6));
  }
  final top = math.max(0.0, box.top - above);
  return PageBox(
    left,
    top,
    right - left,
    math.min(height, box.bottom + below) - top,
  );
}

/// Finds the empty strips between columns: places where several wide pieces of
/// text end on one side while others begin on the other.
List<double> _findGutters(List<PageBox> parts) {
  if (parts.isEmpty) return const [];
  final span =
      parts.map((p) => p.right).reduce(math.max) -
      parts.map((p) => p.left).reduce(math.min);
  final wide = [
    for (final p in parts)
      if (p.width > span * 0.2) p,
  ];
  final gaps = <({double from, double to, PageBox left})>[];
  for (final a in wide) {
    double? to;
    for (final b in wide) {
      if (b.left <= a.right || _gapBetween(a, b) >= 0) continue;
      if (to == null || b.left < to) to = b.left;
    }
    if (to != null) gaps.add((from: a.right, to: to, left: a));
  }
  final gutters = <double>[];
  while (gaps.length >= 3) {
    var best = <({double from, double to, PageBox left})>[];
    for (final gap in gaps) {
      final here = [
        for (final g in gaps)
          if (g.from <= gap.from && g.to > gap.from) g,
      ];
      if (here.length > best.length) best = here;
    }
    if (best.length < 3) break;
    final from = best.map((g) => g.from).reduce(math.max);
    final to = best.map((g) => g.to).reduce(math.min);
    final x = (from + to) / 2;
    gaps.removeWhere(best.contains);
    // Text running across means the spaces only happen to line up.
    final top = best.map((g) => g.left.top).reduce(math.min);
    final bottom = best.map((g) => g.left.bottom).reduce(math.max);
    final across = parts.where(
      (p) => p.left < x && p.right > x && p.top >= top && p.bottom <= bottom,
    );
    if (across.length <= best.length * 0.3) gutters.add(x);
  }
  return gutters..sort();
}

/// Where in the document the clear band belongs for a scroll position.
///
/// It sits in the middle of the screen, but moves to the top at the start of
/// the document and to the bottom at its end, so that every line can be
/// reached by scrolling. [start] and [end] are the first and last values [top]
/// can have, and [screen] is the height on screen, all in document units.
double focusPosition({
  required double top,
  required double start,
  required double end,
  required double screen,
}) {
  final range = end - start;
  if (range <= 0) return top;
  final fromStart = (top - start).clamp(0.0, range), toEnd = range - fromStart;
  if (range < screen) return top + screen * fromStart / range;
  if (fromStart < screen / 2) return top + fromStart;
  if (toEnd < screen / 2) return top + screen - toEnd;
  return top + screen / 2;
}

/// The scroll position that puts the band at [position]: the reverse of
/// [focusPosition].
double scrollForFocus({
  required double position,
  required double start,
  required double end,
  required double screen,
}) {
  final range = end - start;
  if (range <= 0) return start;
  final before = position - start, after = range + screen - before;
  final double top;
  if (range < screen) {
    top = start + before * range / (range + screen);
  } else if (before < screen) {
    top = start + before / 2;
  } else if (after < screen) {
    top = end - after / 2;
  } else {
    top = position - screen / 2;
  }
  return top.clamp(start, end);
}

/// The line that best fits a scroll position, or null when there are none.
///
/// Side by side columns are equally near, so [near] keeps the one being read.
int? lineAt(
  List<({PageBox box, int id})> lines, {
  required double position,
  PageBox? near,
}) {
  double distance(PageBox b) => position < b.top
      ? b.top - position
      : position > b.bottom
      ? position - b.bottom
      : 0;
  int? best, bestNear;
  var least = double.infinity, leastNear = double.infinity;
  var height = 0.0;
  for (final (:box, :id) in lines) {
    final d = distance(box);
    if (d < least) {
      least = d;
      best = id;
      height = box.height;
    }
    if (near != null &&
        _shared(box, near) > math.min(box.width, near.width) * 0.5 &&
        d < leastNear) {
      leastNear = d;
      bestNear = id;
    }
  }
  return bestNear != null && leastNear <= least + height * 1.5
      ? bestNear
      : best;
}
