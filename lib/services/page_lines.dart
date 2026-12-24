// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:isolate';
import 'dart:math' as math;

import 'package:pdfrx/pdfrx.dart' as pdfium;

import '../domain/line_focus.dart';
import '../domain/page_marks.dart';
import 'document_tools.dart';
import 'ocr/line_recognizer.dart' show GrayImage;
import 'ocr/page_reader.dart';

/// Finds the lines on [page] for line focus: from its text, or for a scan from
/// its picture. The words in a scan are not read, only located.
///
/// [rtl] is the order of columns when the text itself does not tell.
Future<PageLines> findPageLines(
  pdfium.PdfPage page, {
  required bool rtl,
}) async {
  final loaded = await page.ensureLoaded();
  final width = loaded.width, height = loaded.height;
  final text = await loaded.loadStructuredText();
  // The same limit as text recognition: a scan can carry a stamp or a number.
  if (text.fullText.trim().length > 20) {
    final pieces = [
      for (final fragment in text.fragments)
        if (fragment.text.trim().isNotEmpty)
          DocumentTools.shownBox(fragment.bounds, loaded),
    ];
    // Text that runs up or down the page has no lines to step through.
    final sideways = pieces.where((p) => p.height > p.width * 3).length;
    if (sideways * 2 > pieces.length) return PageLines.steps(width, height);
    final lines = PageLines.fromPieces(
      pieces,
      width: width,
      height: height,
      rtl: _isArabic(text.fullText),
    );
    if (lines.lines.isNotEmpty) return lines;
  }
  final gray = await DocumentTools.grayPage(loaded, 150);
  return _inBackground(gray, width, height, rtl);
}

// Separate, so that only these values are sent to the isolate.
Future<PageLines> _inBackground(
  GrayImage gray,
  double width,
  double height,
  bool rtl,
) => Isolate.run(() => findImageLines(gray, width, height, rtl: rtl));

/// Finds lines in a picture of a page that is [width] by [height] points.
PageLines findImageLines(
  GrayImage page,
  double width,
  double height, {
  bool rtl = false,
}) {
  if (_isBlank(page)) {
    return PageLines(width: width, height: height, lines: const []);
  }
  final even = evenLight(page);
  final angle = estimateSkew(even);
  final found = findLines(angle == 0 ? even : rotate(even, -angle));
  final x = width / page.width, y = height / page.height;
  final c = math.cos(angle), s = math.sin(angle);
  final cx = page.width / 2, cy = page.height / 2;
  final slope = math.tan(angle) * y / x;
  final lines = PageLines.fromPieces(
    [
      for (final line in found)
        PageBox(
          line.left * x,
          line.top * y,
          (line.right - line.left) * x,
          (line.bottom - line.top) * y,
        ),
    ],
    width: width,
    height: height,
    rtl: rtl,
  );
  if (lines.lines.isEmpty) return PageLines.steps(width, height);
  if (angle == 0) return lines;
  // Back to where the lines are on the crooked page.
  PageBox turned(PageBox box) {
    final dx = (box.left + box.width / 2) / x - cx;
    final dy = (box.top + box.height / 2) / y - cy;
    return PageBox(
      (cx + dx * c - dy * s) * x - box.width / 2,
      (cy + dx * s + dy * c) * y - box.height / 2,
      box.width,
      box.height,
    );
  }

  return PageLines(
    width: width,
    height: height,
    slope: slope,
    lines: [
      for (final line in lines.lines)
        FocusLine(turned(line.box), turned(line.clear)),
    ],
  );
}

/// Whether nearly the whole page is one shade.
bool _isBlank(GrayImage page) {
  final counts = List.filled(256, 0);
  for (final p in page.pixels) {
    counts[p]++;
  }
  final paper = counts.indexOf(counts.reduce(math.max));
  var marks = 0;
  for (var shade = 0; shade < 256; shade++) {
    if ((shade - paper).abs() > 40) marks += counts[shade];
  }
  return marks < page.pixels.length * 0.0001;
}

bool _isArabic(String text) {
  var arabic = 0, other = 0;
  for (final rune in text.runes) {
    if ((rune >= 0x620 && rune <= 0x64A) ||
        (rune >= 0x671 && rune <= 0x6D3) ||
        (rune >= 0xFB50 && rune <= 0xFEFC)) {
      arabic++;
    } else if ((rune >= 0x41 && rune <= 0x5A) ||
        (rune >= 0x61 && rune <= 0x7A) ||
        (rune >= 0xC0 && rune <= 0x24F)) {
      other++;
    }
  }
  return arabic > other;
}
