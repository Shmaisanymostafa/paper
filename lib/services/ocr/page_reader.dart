// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:math' as math;
import 'dart:typed_data';

import 'line_recognizer.dart';

/// A word found on a page image. The box is in image pixels, y down.
class OcrWord {
  const OcrWord(
    this.text,
    this.confidence,
    this.left,
    this.top,
    this.right,
    this.bottom,
  );
  final String text;
  final double confidence;
  final double left, top, right, bottom;
}

/// A line of words in reading order.
class OcrLine {
  const OcrLine(this.words);
  final List<OcrWord> words;
  String get text => words.map((w) => w.text).join(' ');
}

/// Finds the text lines in a page image and reads them.
class PageReader {
  PageReader(this.recognizers) {
    if (recognizers.isEmpty) throw ArgumentError('No recognition model.');
  }

  /// One model per language. Each line is read with the one that fits best.
  final List<LineRecognizer> recognizers;

  /// Words read with less certainty than this are left out.
  static const minConfidence = 0.45;

  /// Above this a line does not need a second opinion.
  static const _certain = 0.985;

  List<OcrLine> read(GrayImage page, {void Function(double)? onProgress}) {
    final even = evenLight(page);
    final angle = estimateSkew(even);
    final straight = angle == 0 ? even : rotate(even, -angle);
    final lines = findLines(straight);
    final read = <TextLine, OcrLine>{};
    var preferred = 0;
    for (final (i, line) in lines.indexed) {
      final (words, model) = _readLine(line, preferred);
      if (words.isNotEmpty) {
        preferred = model;
        read[line] = OcrLine([
          for (final word in words)
            angle == 0 ? word : _turn(word, page, angle),
        ]);
      }
      onProgress?.call((i + 1) / lines.length);
    }
    var arabic = 0, other = 0;
    for (final rune in read.values.expand((l) => l.text.runes)) {
      if (_isRtl(rune)) arabic++;
      if (rune >= 0x41 && _isLtr(rune)) other++;
    }
    return [
      for (final line in columnOrder(read.keys.toList(), rtl: arabic > other))
        read[line]!,
    ];
  }

  (List<OcrWord>, int) _readLine(TextLine line, int preferred) {
    var best = <_Word>[];
    var bestScore = -1.0, bestModel = preferred;
    final others = <List<_Word>>[];
    for (var i = 0; i < recognizers.length; i++) {
      final model = (preferred + i) % recognizers.length;
      final words = _split(recognizers[model].recognize(line.image));
      final score = _score(words);
      if (score > bestScore) {
        if (best.isNotEmpty) others.add(best);
        best = words;
        bestScore = score;
        bestModel = model;
      } else if (words.isNotEmpty) {
        others.add(words);
      }
      if (bestScore >= _certain) break;
    }
    // A line can mix languages: where another model is clearly surer about a
    // stretch of the line, use its words there.
    for (final other in others) {
      best = _mix(best, other);
    }
    final kept = [
      for (final w in best)
        if (w.confidence >= minConfidence && w.text.trim().isNotEmpty) w,
    ];
    return (
      [
        for (final w in readingOrder(kept, (w) => w.text))
          OcrWord(
            logicalText(w.text),
            w.confidence,
            line.left + w.start,
            line.top.toDouble(),
            line.left + w.end,
            line.bottom.toDouble(),
          ),
      ],
      bestModel,
    );
  }

  static double _score(List<_Word> words) {
    var sum = 0.0, length = 0;
    for (final w in words) {
      sum += w.confidence * w.text.length;
      length += w.text.length;
    }
    return length == 0 ? 0 : sum / length;
  }

  static List<_Word> _split(List<RecognizedGlyph> glyphs) {
    final words = <_Word>[];
    var from = 0;
    for (var i = 0; i <= glyphs.length; i++) {
      if (i < glyphs.length && glyphs[i].text != ' ') continue;
      if (i > from) {
        final part = glyphs.sublist(from, i);
        words.add(
          _Word(
            part.map((g) => g.text).join(),
            part.fold(0.0, (sum, g) => sum + g.confidence) / part.length,
            part.first.start,
            part.last.end,
          ),
        );
      }
      from = i + 1;
    }
    return words;
  }

  static List<_Word> _mix(List<_Word> main, List<_Word> other) {
    final result = <_Word>[];
    var i = 0;
    while (i < main.length) {
      // Grow a group until both readings break at the same place.
      var end = i + 1;
      late List<_Word> rival;
      while (true) {
        final left = i == 0 ? double.negativeInfinity : main[i].start;
        final right = end == main.length ? double.infinity : main[end].start;
        rival = [
          for (final w in other)
            if (w.middle >= left && w.middle < right) w,
        ];
        final spills =
            end < main.length &&
            rival.isNotEmpty &&
            rival.last.end > main[end].start + main[end].width * 0.3;
        if (!spills) break;
        end++;
      }
      final group = main.sublist(i, end);
      final better =
          rival.isNotEmpty &&
          _score(group) < 0.9 &&
          _score(rival) > _score(group) + 0.05;
      result.addAll(better ? rival : group);
      i = end;
    }
    return result;
  }

  static OcrWord _turn(OcrWord w, GrayImage page, double angle) {
    final cx = page.width / 2, cy = page.height / 2;
    final x = (w.left + w.right) / 2 - cx, y = (w.top + w.bottom) / 2 - cy;
    final c = math.cos(angle), s = math.sin(angle);
    final mx = cx + x * c - y * s, my = cy + x * s + y * c;
    final hw = (w.right - w.left) / 2, hh = (w.bottom - w.top) / 2;
    return OcrWord(w.text, w.confidence, mx - hw, my - hh, mx + hw, my + hh);
  }
}

class _Word {
  const _Word(this.text, this.confidence, this.start, this.end);
  final String text;
  final double confidence, start, end;
  double get middle => (start + end) / 2;
  double get width => end - start;
}

bool _isRtl(int rune) =>
    (rune >= 0x590 && rune <= 0x8FF && !_isArabicDigit(rune)) ||
    (rune >= 0xFB1D && rune <= 0xFEFC);
bool _isArabicDigit(int rune) =>
    (rune >= 0x660 && rune <= 0x669) || (rune >= 0x6F0 && rune <= 0x6F9);
bool _isLtr(int rune) =>
    (rune >= 0x30 && rune <= 0x39) ||
    _isArabicDigit(rune) ||
    (rune >= 0x41 && rune <= 0x5A) ||
    (rune >= 0x61 && rune <= 0x7A) ||
    (rune >= 0xC0 && rune < 0x590);

/// Turns a word from left-to-right page order into typing order.
String logicalText(String visual) {
  final runes = visual.runes.toList();
  if (!runes.any(_isRtl)) return visual;
  const mirrored = {
    0x28: 0x29, 0x29: 0x28, 0x5B: 0x5D, 0x5D: 0x5B, //
    0xAB: 0xBB, 0xBB: 0xAB, 0x3C: 0x3E, 0x3E: 0x3C,
  };
  final out = <int>[];
  var i = runes.length - 1;
  while (i >= 0) {
    if (_isLtr(runes[i])) {
      // Numbers and Latin words inside Arabic keep their own direction.
      var start = i;
      while (start > 0 &&
          (_isLtr(runes[start - 1]) ||
              (start > 1 &&
                  const {
                    0x2E,
                    0x2C,
                    0x2F,
                    0x3A,
                    0x2D,
                  }.contains(runes[start - 1]) &&
                  _isLtr(runes[start - 2])))) {
        start--;
      }
      out.addAll(runes.sublist(start, i + 1));
      i = start - 1;
    } else {
      out.add(mirrored[runes[i]] ?? runes[i]);
      i--;
    }
  }
  return String.fromCharCodes(out);
}

/// Orders the words of a line, given left to right, for reading: from the
/// right when the line is mostly Arabic, keeping Latin phrases together.
List<T> readingOrder<T>(List<T> words, String Function(T) text) {
  var rtl = 0, ltr = 0;
  for (final w in words) {
    for (final r in text(w).runes) {
      if (_isRtl(r)) rtl++;
      if (r >= 0x41 && _isLtr(r) && !_isArabicDigit(r)) ltr++;
    }
  }
  final base = rtl > ltr;
  bool opposite(T w) {
    final runes = text(w).runes;
    return base
        ? !runes.any(_isRtl) && runes.any((r) => r >= 0x41 && _isLtr(r))
        : runes.any(_isRtl);
  }

  final ordered = base ? words.reversed.toList() : [...words];
  for (var i = 0; i < ordered.length; i++) {
    if (!opposite(ordered[i])) continue;
    var end = i + 1;
    while (end < ordered.length && opposite(ordered[end])) {
      end++;
    }
    ordered.setRange(i, end, ordered.sublist(i, end).reversed.toList());
    i = end;
  }
  return ordered;
}

/// One text line cut out of a page, without marks from the lines around it.
class TextLine {
  const TextLine(this.image, this.left, this.top, this.right, this.bottom);
  final GrayImage image;
  final int left, top, right, bottom;
}

class _Part {
  _Part(this.left, this.top, this.right, this.bottom);
  int left, top, right, bottom; // right and bottom are exclusive
  int ink = 0;
  int line = -1;
  int get width => right - left;
  int get height => bottom - top;
}

class _Row {
  _Row(_Part first) : parts = [first], left = first.left, right = first.right;
  final List<_Part> parts;
  int left, right;
  late int top = parts.first.top, bottom = parts.first.bottom;
  void add(_Part p) {
    parts.add(p);
    left = math.min(left, p.left);
    right = math.max(right, p.right);
    // Follow a drifting line: recent letters count more than old ones.
    top = parts.length == 2 ? math.min(top, p.top) : ((top * 3 + p.top) ~/ 4);
    bottom = parts.length == 2
        ? math.max(bottom, p.bottom)
        : ((bottom * 3 + p.bottom) ~/ 4);
  }
}

/// Marks dark pixels: those clearly darker than their surroundings, so
/// shadows and uneven light on a photo do not turn into ink.
Uint8List findInk(GrayImage image) {
  final w = image.width, h = image.height;
  final sums = Uint32List((w + 1) * (h + 1));
  for (var y = 0; y < h; y++) {
    var row = 0;
    for (var x = 0; x < w; x++) {
      row += image.pixels[y * w + x];
      sums[(y + 1) * (w + 1) + x + 1] = sums[y * (w + 1) + x + 1] + row;
    }
  }
  final half = math.max(8, math.max(w, h) ~/ 60);
  final ink = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    final y0 = math.max(0, y - half), y1 = math.min(h, y + half + 1);
    for (var x = 0; x < w; x++) {
      final x0 = math.max(0, x - half), x1 = math.min(w, x + half + 1);
      final sum =
          sums[y1 * (w + 1) + x1] -
          sums[y0 * (w + 1) + x1] -
          sums[y1 * (w + 1) + x0] +
          sums[y0 * (w + 1) + x0];
      final mean = sum / ((x1 - x0) * (y1 - y0));
      final value = image.pixels[y * w + x];
      if (value < mean * 0.82 && mean - value > 18) ink[y * w + x] = 1;
    }
  }
  return ink;
}

/// Evens out shadows and uneven light, so the paper is white everywhere.
GrayImage evenLight(GrayImage image) {
  final w = image.width, h = image.height;
  final tile = math.max(16, math.max(w, h) ~/ 60);
  final across = (w / tile).ceil(), down = (h / tile).ceil();
  var paper = Float32List(across * down);
  final counts = Int32List(256);
  for (var ty = 0; ty < down; ty++) {
    for (var tx = 0; tx < across; tx++) {
      counts.fillRange(0, 256, 0);
      var total = 0;
      for (var y = ty * tile; y < math.min(h, (ty + 1) * tile); y++) {
        for (var x = tx * tile; x < math.min(w, (tx + 1) * tile); x++) {
          counts[image.pixels[y * w + x]]++;
          total++;
        }
      }
      var level = 255, seen = counts[255];
      while (seen < total * 0.2 && level > 0) {
        seen += counts[--level];
      }
      paper[ty * across + tx] = level.toDouble();
    }
  }
  // Tiles filled by large letters or pictures take the light around them.
  for (var pass = 0; pass < 2; pass++) {
    final wider = Float32List(paper.length);
    for (var ty = 0; ty < down; ty++) {
      for (var tx = 0; tx < across; tx++) {
        final around = [
          for (
            var y = math.max(0, ty - 1);
            y <= math.min(down - 1, ty + 1);
            y++
          )
            for (
              var x = math.max(0, tx - 1);
              x <= math.min(across - 1, tx + 1);
              x++
            )
              paper[y * across + x],
        ]..sort();
        final own = paper[ty * across + tx];
        wider[ty * across + tx] = math.max(
          own,
          around[(around.length * 0.7).floor()],
        );
      }
    }
    paper = wider;
  }
  final out = GrayImage(w, h);
  for (var y = 0; y < h; y++) {
    final fy = ((y + 0.5) / tile - 0.5).clamp(0.0, down - 1.0);
    final y0 = fy.floor(), y1 = math.min(down - 1, y0 + 1);
    for (var x = 0; x < w; x++) {
      final fx = ((x + 0.5) / tile - 0.5).clamp(0.0, across - 1.0);
      final x0 = fx.floor(), x1 = math.min(across - 1, x0 + 1);
      final a = paper[y0 * across + x0], b = paper[y0 * across + x1];
      final c = paper[y1 * across + x0], d = paper[y1 * across + x1];
      final top = a + (b - a) * (fx - x0), low = c + (d - c) * (fx - x0);
      // Dark areas stay dark: only paper is lifted to white.
      final light = math.max(70.0, top + (low - top) * (fy - y0));
      final value = image.pixels[y * w + x] * 255 / light;
      out.pixels[y * w + x] = value >= 255 ? 255 : value.round();
    }
  }
  return out;
}

/// Ink that belongs to a ruled line rather than to a letter.
const _rule = 2;

/// Marks long straight lines, such as table borders, in [ink].
void _markRules(Uint8List ink, int w, int h) {
  final original = Uint8List.fromList(ink);
  void sweep(int lines, int length, int lineStep, int step, int least) {
    for (var l = 0; l < lines; l++) {
      var from = -1, gap = 0;
      for (var i = 0; i <= length; i++) {
        final on = i < length && original[l * lineStep + i * step] != 0;
        if (on) {
          if (from < 0) from = i;
          gap = 0;
        } else if (from >= 0 && (++gap > 2 || i == length)) {
          final end = i - gap + 1;
          if (end - from >= least) {
            for (var j = from; j < end; j++) {
              final at = l * lineStep + j * step;
              if (ink[at] != 0) ink[at] = _rule;
            }
          }
          from = -1;
          gap = 0;
        }
      }
    }
  }

  sweep(h, w, w, 1, math.max(60, w ~/ 14));
  sweep(w, h, 1, w, math.max(60, h ~/ 22));
}

/// Finds text lines, top to bottom, with side-by-side columns kept apart.
List<TextLine> findLines(GrayImage page) {
  final w = page.width, h = page.height;
  final ink = findInk(page);
  _markRules(ink, w, h);
  final labels = Int32List(w * h);
  final parts = _components(ink, w, h, labels);
  final letters = [
    for (final p in parts)
      if (p.height >= 5 &&
          p.height < h * 0.15 &&
          p.width < w * 0.6 &&
          p.width < p.height * 25)
        p,
  ];
  if (letters.isEmpty) return const [];
  final heights = [for (final p in letters) p.height]..sort();
  final tall = heights[(heights.length * 0.9).floor()];
  final body = heights.where((v) => v >= tall * 0.35).toList();
  final size = body[body.length ~/ 2];

  final main = [
    for (final p in letters)
      if (p.height >= size * 0.55 && p.height <= size * 5) p,
  ]..sort((a, b) => a.left.compareTo(b.left));
  final rows = <_Row>[];
  for (final p in main) {
    _Row? best;
    var bestOverlap = 0.0;
    for (final row in rows) {
      final reach = math.max(size, math.min(p.height, row.bottom - row.top));
      if (p.left - row.right > reach * 2.2) continue;
      final shared = math.min(row.bottom, p.bottom) - math.max(row.top, p.top);
      final overlap = shared / math.min(row.bottom - row.top, p.height);
      if (overlap > 0.4 && overlap > bestOverlap) {
        best = row;
        bestOverlap = overlap;
      }
    }
    best == null ? rows.add(_Row(p)) : best.add(p);
  }
  for (final row in rows) {
    row
      ..top = row.parts.map((p) => p.top).reduce(math.min)
      ..bottom = row.parts.map((p) => p.bottom).reduce(math.max);
  }
  _joinSplitRows(rows, size);
  for (final (i, row) in rows.indexed) {
    for (final p in row.parts) {
      p.line = i;
    }
  }
  // Dots, accents and punctuation go to the nearest line.
  for (final p in parts) {
    if (p.line >= 0 || p.height >= size * 0.9 || p.ink < 3) continue;
    if (p.width > size * 2.5) continue;
    final middle = (p.top + p.bottom) / 2;
    var nearest = size * 0.8;
    for (final (i, row) in rows.indexed) {
      if (p.right < row.left - size || p.left > row.right + size) continue;
      final distance = middle < row.top
          ? row.top - middle
          : middle > row.bottom
          ? middle - row.bottom
          : 0.0;
      // Leftovers of ruled lines above or below the text are not letters.
      if (distance > 0 && p.width > size * 0.8 && p.width > p.height * 3) {
        continue;
      }
      if (distance < nearest) {
        nearest = distance;
        p.line = i;
      }
    }
  }
  final members = List.generate(rows.length, (_) => <_Part>[]);
  for (final p in parts) {
    if (p.line >= 0) members[p.line].add(p);
  }
  final lines = <TextLine>[];
  for (final (i, group) in members.indexed) {
    var left = w, top = h, right = 0, bottom = 0;
    for (final p in group) {
      left = math.min(left, p.left);
      top = math.min(top, p.top);
      right = math.max(right, p.right);
      bottom = math.max(bottom, p.bottom);
    }
    if (right - left < size * 0.4) continue;
    final pad = math.max(2, (bottom - top) ~/ 10);
    final l = left - pad * 2, t = top - pad;
    final crop = page.crop(l, t, right + pad * 2, bottom + pad);
    final paper = _paper(crop);
    // Clear marks that belong elsewhere, with the soft edge around them.
    final fringe = math.max(1, size ~/ 8);
    int owner(int x, int y) {
      if (x < 0 || y < 0 || x >= w || y >= h) return -1;
      final label = labels[y * w + x];
      if (ink[y * w + x] == _rule) return 0;
      return label == 0 ? -1 : (parts[label - 1].line == i ? 1 : 0);
    }

    for (var y = 0; y < crop.height; y++) {
      for (var x = 0; x < crop.width; x++) {
        if (owner(l + x, t + y) != 0) continue;
        for (var dy = -fringe; dy <= fringe; dy++) {
          for (var dx = -fringe; dx <= fringe; dx++) {
            final cx = x + dx, cy = y + dy;
            if (cx < 0 || cy < 0 || cx >= crop.width || cy >= crop.height) {
              continue;
            }
            if (owner(l + cx, t + cy) != 1) {
              crop.pixels[cy * crop.width + cx] = paper;
            }
          }
        }
      }
    }
    lines.add(TextLine(crop, left, top, right, bottom));
  }
  return columnOrder(lines);
}

/// Joins rows that were started separately but sit on the same line.
void _joinSplitRows(List<_Row> rows, int size) {
  for (var i = 0; i < rows.length; i++) {
    for (var j = rows.length - 1; j > i; j--) {
      final a = rows[i], b = rows[j];
      final shared = math.min(a.bottom, b.bottom) - math.max(a.top, b.top);
      final least = math.min(a.bottom - a.top, b.bottom - b.top);
      final gap = math.max(a.left, b.left) - math.min(a.right, b.right);
      if (shared > least * 0.6 && gap < size * 2) {
        a.parts.addAll(b.parts);
        a
          ..left = math.min(a.left, b.left)
          ..right = math.max(a.right, b.right)
          ..top = math.min(a.top, b.top)
          ..bottom = math.max(a.bottom, b.bottom);
        rows.removeAt(j);
      }
    }
  }
}

/// Reads down one column before starting the next. Columns go left to right,
/// or right to left for a page that is mostly Arabic.
List<TextLine> columnOrder(List<TextLine> lines, {bool rtl = false}) {
  final left = [...lines]..sort((a, b) => a.top.compareTo(b.top));
  // Lines that start level with each other count as one row.
  for (var i = 0; i < left.length;) {
    var end = i + 1;
    while (end < left.length &&
        left[end].top < left[i].top + (left[i].bottom - left[i].top) * 0.5) {
      end++;
    }
    final row = left.sublist(i, end)
      ..sort(
        (a, b) => rtl ? b.right.compareTo(a.right) : a.left.compareTo(b.left),
      );
    left.setRange(i, end, row);
    i = end;
  }
  final ordered = <TextLine>[];
  while (left.isNotEmpty) {
    var current = left.removeAt(0);
    ordered.add(current);
    while (true) {
      TextLine? next;
      for (final line in left) {
        if (line.top < current.top + (current.bottom - current.top) * 0.5) {
          continue;
        }
        final shared =
            math.min(line.right, current.right) -
            math.max(line.left, current.left);
        if (shared <= 0) continue;
        next = line;
        break;
      }
      // Stop a column when the next line also spans a neighbour that has not
      // been read yet, such as a heading across both columns.
      if (next == null) break;
      final blocked = left.any(
        (l) =>
            l.bottom <= next!.top &&
            math.min(l.right, next.right) > math.max(l.left, next.left),
      );
      if (blocked) break;
      left.remove(next);
      ordered.add(next);
      current = next;
    }
  }
  return ordered;
}

int _paper(GrayImage image) {
  final counts = Int32List(256);
  for (final p in image.pixels) {
    counts[p]++;
  }
  var best = 255;
  for (var i = 128; i < 256; i++) {
    if (counts[i] > counts[best]) best = i;
  }
  return best;
}

/// Labels touching ink (eight directions). Labels start at 1.
List<_Part> _components(Uint8List ink, int w, int h, Int32List labels) {
  final parts = <_Part>[];
  final stack = <int>[];
  for (var start = 0; start < ink.length; start++) {
    if (ink[start] != 1 || labels[start] != 0) continue;
    final x0 = start % w, y0 = start ~/ w;
    final part = _Part(x0, y0, x0 + 1, y0 + 1);
    parts.add(part);
    final label = parts.length;
    labels[start] = label;
    stack.add(start);
    while (stack.isNotEmpty) {
      final at = stack.removeLast();
      final x = at % w, y = at ~/ w;
      part.ink++;
      if (x < part.left) part.left = x;
      if (x >= part.right) part.right = x + 1;
      if (y < part.top) part.top = y;
      if (y >= part.bottom) part.bottom = y + 1;
      for (var dy = -1; dy <= 1; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= h) continue;
        for (var dx = -1; dx <= 1; dx++) {
          final nx = x + dx;
          if (nx < 0 || nx >= w) continue;
          final next = ny * w + nx;
          if (ink[next] == 1 && labels[next] == 0) {
            labels[next] = label;
            stack.add(next);
          }
        }
      }
    }
  }
  return parts;
}

/// How far the text is turned clockwise, in radians, within about 6 degrees.
/// Returns 0 when the page is straight or there is too little to tell.
double estimateSkew(GrayImage page) {
  final step = math.max(1, math.max(page.width, page.height) ~/ 900);
  final small = step == 1
      ? page
      : page.scaledTo(page.width ~/ step, page.height ~/ step);
  final ink = findInk(small);
  final xs = <int>[], ys = <int>[];
  for (var i = 0; i < ink.length; i++) {
    if (ink[i] != 0) {
      xs.add(i % small.width);
      ys.add(i ~/ small.width);
    }
  }
  if (xs.length < 200) return 0;
  double sharpness(double angle) {
    final slope = math.tan(angle);
    final offset = small.width;
    final counts = Int32List(small.height + 2 * offset);
    for (var i = 0; i < xs.length; i++) {
      counts[(ys[i] - xs[i] * slope).round() + offset]++;
    }
    var sum = 0.0;
    for (var i = 1; i < counts.length; i++) {
      final d = (counts[i] - counts[i - 1]).toDouble();
      sum += d * d;
    }
    return sum;
  }

  const degree = math.pi / 180;
  final flat = sharpness(0);
  var best = 0.0, top = flat;
  for (var a = -6.0; a <= 6; a += 0.5) {
    final s = sharpness(a * degree);
    if (s > top) {
      top = s;
      best = a;
    }
  }
  final coarse = best;
  for (var a = coarse - 0.4; a <= coarse + 0.4; a += 0.1) {
    final s = sharpness(a * degree);
    if (s > top) {
      top = s;
      best = a;
    }
  }
  return best.abs() < 0.25 || top < flat * 1.1 ? 0 : best * degree;
}

/// Turns the image clockwise around its centre, keeping its size.
GrayImage rotate(GrayImage image, double angle) {
  final w = image.width, h = image.height;
  final out = GrayImage(w, h);
  final c = math.cos(angle), s = math.sin(angle);
  final cx = w / 2, cy = h / 2;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final dx = x - cx, dy = y - cy;
      final sx = cx + dx * c + dy * s, sy = cy - dx * s + dy * c;
      final x0 = sx.floor(), y0 = sy.floor();
      if (x0 < 0 || y0 < 0 || x0 + 1 >= w || y0 + 1 >= h) {
        out.pixels[y * w + x] = 255;
        continue;
      }
      final fx = sx - x0, fy = sy - y0, at = y0 * w + x0;
      final top = image.pixels[at] * (1 - fx) + image.pixels[at + 1] * fx;
      final low =
          image.pixels[at + w] * (1 - fx) + image.pixels[at + w + 1] * fx;
      out.pixels[y * w + x] = (top * (1 - fy) + low * fy).round();
    }
  }
  return out;
}
