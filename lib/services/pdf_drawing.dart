// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bidi/bidi.dart' as bidi;
import 'package:pdf_cos/pdf_cos.dart';
import 'package:pdf_document/pdf_document.dart';

import '../domain/library.dart';
import '../domain/page_marks.dart';

/// The fonts written into PDFs, as raw TrueType files.
class DrawingFonts {
  const DrawingFonts({
    required this.latin,
    required this.latinBold,
    required this.arabic,
    required this.arabicBold,
  });
  final Uint8List latin, latinBold, arabic, arabicBold;
}

final _arabicLetters = RegExp('[\u0590-\u08FF\uFB1D-\uFEFC]');

/// Text laid out for drawing: letters joined and in left-to-right order.
class _Run {
  const _Run(this.font, this.glyphs, this.width);
  final PdfEmbeddedFont font;
  final String glyphs;
  final double width;
}

/// Lays out text with the bundled fonts: joins Arabic letters and puts mixed
/// text in the order it is drawn.
class TextShaper {
  TextShaper(DrawingFonts fonts)
    : _fonts = [
        for (final (i, bytes) in [
          fonts.latin,
          fonts.latinBold,
          fonts.arabic,
          fonts.arabicBold,
        ].indexed)
          PdfEmbeddedFont.parse(bytes, resourceName: 'CavePaperF$i'),
      ];
  TextShaper._none() : _fonts = const [];
  final List<PdfEmbeddedFont> _fonts;

  _Run _run(String text, double size, bool bold) {
    final arabic = _arabicLetters.hasMatch(text);
    final font = _fonts[(arabic ? 2 : 0) + (bold ? 1 : 0)];
    final clean = text.replaceAll('\t', '    ');
    final shaped = arabic ? _joined(clean, font) : clean;
    if (!shaped.runes.every((r) => r == 0x20 || font.glyphForRune(r) != 0)) {
      throw const UnsupportedTextException();
    }
    return _Run(font, shaped, font.measure(shaped, size));
  }

  /// Joins Arabic letters and puts them in the order they are drawn.
  static String _joined(String text, PdfEmbeddedFont font) {
    // The bidi package fails when a text starts with a character that it
    // splits up, such as "…" or "ﻻ". A neutral first character, taken out
    // again, avoids that and does not change the order.
    const guard = 0xFFFC, none = 0xFFFF;
    final List<int> visual;
    try {
      visual = bidi.logicalToVisual(
        String.fromCharCode(guard) + text.replaceAll('\uFFFC', ''),
      );
    } on RangeError {
      throw const UnsupportedTextException();
    }
    return String.fromCharCodes([
      for (final c in visual)
        if (c != guard && c != none)
          // A shadda with a vowel, for fonts without a joined form of the two.
          if (_vowelWithShadda[c] case final vowel?
              when font.glyphForRune(c) == 0) ...[
            0x0651,
            vowel,
          ] else
            c,
    ]);
  }

  static const _vowelWithShadda = {
    0xFC5E: 0x064C,
    0xFC5F: 0x064D,
    0xFC60: 0x064E,
    0xFC61: 0x064F,
    0xFC62: 0x0650,
  };

  /// The width of the widest line of [text]. Throws an
  /// [UnsupportedTextException] for letters the fonts do not have.
  double measure(String text, double size, {bool bold = false}) => text
      .split('\n')
      .map((line) => _run(line, size, bold).width)
      .fold(0, math.max);
}

/// Adds content on top of the pages of a PDF as an incremental
/// update: the original bytes are kept and everything new is appended.
///
/// All positions are for the page as shown, in points from its top-left
/// corner, whatever rotation or crop box the page has.
class PdfDrawing {
  PdfDrawing(this.document, DrawingFonts fonts)
    : _updater = CosIncrementalUpdater(document.cos),
      _shaper = TextShaper(fonts);

  /// Only for converting positions; nothing can be written with it.
  PdfDrawing.frames(this.document)
    : _updater = CosIncrementalUpdater(document.cos),
      _shaper = TextShaper._none();

  final PdfDocument document;
  final CosIncrementalUpdater _updater;
  final TextShaper _shaper;
  final _pages = <int, PageDrawing>{};
  final _forms = <(CosStream, Set<PdfEmbeddedFont>)>[];
  final _images = Map<Uint8List, CosReference>.identity();

  PageDrawing page(int number) => _pages.putIfAbsent(
    number,
    () => PageDrawing._(this, document.page(number - 1)),
  );

  /// Writes everything drawn so far and returns the new file.
  Uint8List save() {
    final fontResources = CosDictionary();
    for (final font in _shaper._fonts) {
      if (_pages.values.any((p) => p._usedFonts.contains(font)) ||
          _forms.any((f) => f.$2.contains(font))) {
        final resource = font.buildResource(_updater.addObject);
        fontResources[font.resourceName] = _updater.addObject(
          resource[font.resourceName]!,
        );
      }
    }
    for (final page in _pages.values) {
      page._finish(fontResources);
    }
    for (final (form, fonts) in _forms) {
      form.dictionary['Resources'] = CosDictionary({
        'Font': CosDictionary({
          for (final font in fonts)
            font.resourceName: fontResources[font.resourceName]!,
        }),
      });
    }
    return _updater.save();
  }

  CosReference _image(Uint8List bytes) => _images.putIfAbsent(bytes, () {
    final PdfEmbeddableImage image;
    try {
      image = PdfEmbeddableImage.decode(bytes);
    } on Object {
      throw const LibraryFormatException('This picture cannot be used.');
    }
    return _updater.addObject(image.toXObject(_updater.addObject));
  });

  _Run _run(String text, double size, bool bold) =>
      _shaper._run(text, size, bold);

  /// Gives a form field's [widget] an appearance showing [text] with the
  /// bundled fonts, for letters that standard PDF fonts do not have.
  void fieldAppearance(
    CosDictionary widget,
    PdfRect rect,
    String text, {
    required bool multiline,
    double size = 0,
    int color = 0,
  }) {
    final lines = multiline ? text.split('\n') : [text.replaceAll('\n', ' ')];
    var points = size > 0
        ? size
        : multiline
        ? 11.0
        : (rect.height * 0.62).clamp(4.0, 14.0);
    final widest = measure(lines.join('\n'), points);
    if (widest > rect.width - 4) points *= (rect.width - 4) / widest;
    final content = ContentWriter()
      ..raw('/Tx BMC\n')
      ..save()
      ..rect(1, 1, rect.width - 2, rect.height - 2)
      ..clip();
    final used = <PdfEmbeddedFont>{};
    for (final (i, line) in lines.indexed) {
      if (line.trim().isEmpty) continue;
      final run = _run(line, points, false);
      used.add(run.font);
      final x = _arabicLetters.hasMatch(line)
          ? rect.width - 2 - run.width
          : 2.0;
      final y = multiline
          ? rect.height - 2 - points * (1.05 + i * TextMark.lineHeight)
          : (rect.height - points) / 2 + points * 0.25;
      content
        ..beginText()
        ..font(run.font.resourceName, points)
        ..fillColor(color)
        ..textAt(x, y)
        ..showGlyphHex(run.font.encodeHex(run.glyphs))
        ..endText();
    }
    content
      ..restore()
      ..raw('EMC\n');
    final data = content.takeBytes();
    final form = CosStream(
      CosDictionary({
        'Type': const CosName('XObject'),
        'Subtype': const CosName('Form'),
        'BBox': CosArray([
          const CosInteger(0),
          const CosInteger(0),
          CosReal(rect.width),
          CosReal(rect.height),
        ]),
        'Length': CosInteger(data.length),
      }),
      data,
    );
    _forms.add((form, used));
    widget['AP'] = CosDictionary({'N': _updater.addObject(form)});
    _updater.markChanged(widget);
  }

  /// The width of the widest line of [text].
  double measure(String text, double size, {bool bold = false}) =>
      _shaper.measure(text, size, bold: bold);
}

/// The text has letters that the bundled fonts cannot draw.
class UnsupportedTextException extends LibraryFormatException {
  const UnsupportedTextException()
    : super('Only Latin and Arabic letters can be added.');
}

/// Collects what is drawn on one page.
class PageDrawing {
  PageDrawing._(this._drawing, this._page) {
    final box = _page.cropBox, turn = _page.rotation;
    final sideways = turn == 90 || turn == 270;
    width = sideways ? box.height : box.width;
    height = sideways ? box.width : box.height;
    // Shown page (y up) to the page's own coordinates.
    _frame = switch (turn) {
      90 => [0, 1, -1, 0, box.right, box.bottom],
      180 => [-1, 0, 0, -1, box.right, box.top],
      270 => [0, -1, 1, 0, box.left, box.top],
      _ => [1, 0, 0, 1, box.left, box.bottom],
    };
  }

  final PdfDrawing _drawing;
  final PdfPage _page;
  late final double width, height;
  late final List<double> _frame;
  final _content = ContentWriter();
  final _usedFonts = <PdfEmbeddedFont>{};
  final _pictures = <String, CosReference>{};
  final _states = <String, CosDictionary>{};

  /// A shown box in the page's own coordinates.
  PdfRect toPage(PageBox box) {
    final [a, b, c, d, e, f] = _frame;
    final y0 = height - box.bottom, y1 = height - box.top;
    return PdfRect.normalized(
      a * box.left + c * y0 + e,
      b * box.left + d * y0 + f,
      a * box.right + c * y1 + e,
      b * box.right + d * y1 + f,
    );
  }

  /// A box in the page's own coordinates, as shown.
  PageBox toShown(PdfRect r) {
    final [a, b, c, d, e, f] = _frame;
    // The frame only turns and moves, so its inverse is its transpose.
    double x(double px, double py) => a * (px - e) + b * (py - f);
    double y(double px, double py) => c * (px - e) + d * (py - f);
    final x0 = x(r.left, r.bottom), x1 = x(r.right, r.top);
    final y0 = y(r.left, r.bottom), y1 = y(r.right, r.top);
    return PageBox(
      math.min(x0, x1),
      height - math.max(y0, y1),
      (x1 - x0).abs(),
      (y1 - y0).abs(),
    );
  }

  /// Writes [text] with its first line's top-left at ([left], [top]). Arabic
  /// lines are set against the right edge of [boxWidth].
  void text(
    String text, {
    required double left,
    required double top,
    required double size,
    double boxWidth = 0,
    int color = 0,
    bool bold = false,
  }) {
    final lines = text.split('\n');
    final widest = _drawing.measure(text, size, bold: bold);
    final span = math.max(boxWidth, widest);
    for (final (i, line) in lines.indexed) {
      if (line.trim().isEmpty) continue;
      final run = _drawing._run(line, size, bold);
      final right = _arabicLetters.hasMatch(line);
      final x = right ? left + span - run.width : left;
      final baseline = top + size * (1.05 + i * TextMark.lineHeight);
      _show(run, x, height - baseline, size, color);
    }
  }

  /// Writes one line with its baseline starting at ([x], [baseline]).
  void line(
    String text, {
    required double x,
    required double baseline,
    required double size,
    int color = 0,
    bool bold = false,
  }) =>
      _show(_drawing._run(text, size, bold), x, height - baseline, size, color);

  void _show(_Run run, double x, double y, double size, int color) {
    _usedFonts.add(run.font);
    _content
      ..beginText()
      ..op('Tr', [0])
      ..font(run.font.resourceName, size)
      ..fillColor(color)
      ..textAt(x, y)
      ..showGlyphHex(run.font.encodeHex(run.glyphs))
      ..endText();
  }

  /// Large see-through text across the middle of the page.
  void watermark(WatermarkOptions options) {
    final angle = options.diagonal ? math.atan2(height, width) : 0.0;
    final room = options.diagonal
        ? math.sqrt(width * width + height * height) * 0.62
        : width * 0.75;
    final unit = _drawing.measure(options.text, 100, bold: true);
    if (unit <= 0) return;
    final size = math.min(room / unit * 100, height * 0.18);
    final run = _drawing._run(options.text, size, true);
    _states['CavePaperG'] = CosDictionary({
      'Type': const CosName('ExtGState'),
      'ca': CosReal(options.opacity),
      'CA': CosReal(options.opacity),
    });
    // Drawn solid in its own group, then made see-through as a whole, so
    // joined Arabic letters do not show darker where they overlap.
    final data =
        (ContentWriter()
              ..beginText()
              ..font(run.font.resourceName, size)
              ..fillColor(options.color)
              ..textAt(-run.width / 2, -size * 0.35)
              ..showGlyphHex(run.font.encodeHex(run.glyphs))
              ..endText())
            .takeBytes();
    final group = CosStream(
      CosDictionary({
        'Type': const CosName('XObject'),
        'Subtype': const CosName('Form'),
        'BBox': CosArray([
          CosReal(-run.width),
          CosReal(-size * 1.5),
          CosReal(run.width),
          CosReal(size * 1.5),
        ]),
        'Group': CosDictionary({
          'S': const CosName('Transparency'),
          'I': CosBoolean(true),
        }),
        'Length': CosInteger(data.length),
      }),
      data,
    );
    _drawing._forms.add((group, {run.font}));
    _pictures['CavePaperW'] = _drawing._updater.addObject(group);
    final c = math.cos(angle), s = math.sin(angle);
    _content
      ..save()
      ..extGState('CavePaperG')
      ..concatMatrix(c, s, -s, c, width / 2, height / 2)
      ..drawXObject('CavePaperW')
      ..restore();
  }

  void picture(PageBox box, Uint8List bytes) {
    final reference = _drawing._image(bytes);
    final name = 'CavePaperI${reference.objectNumber}';
    _pictures[name] = reference;
    _content
      ..save()
      ..concatMatrix(box.width, 0, 0, box.height, box.left, height - box.bottom)
      ..drawXObject(name)
      ..restore();
  }

  void signature(PageBox box, Signature signature) {
    if (signature.image case final image?) {
      picture(box, image);
      return;
    }
    _content
      ..save()
      ..strokeColor(signature.color)
      ..lineWidth(box.width * signature.weight)
      ..lineCap(1)
      ..lineJoin(1);
    for (final stroke in signature.strokes) {
      for (var i = 0; i < stroke.length; i += 2) {
        final x = box.left + stroke[i] * box.width;
        final y = height - box.top - stroke[i + 1] * box.height;
        i == 0 ? _content.moveTo(x, y) : _content.lineTo(x, y);
      }
      _content.stroke();
    }
    _content.restore();
  }

  /// Puts invisible text over [box], so a scanned word can be found,
  /// selected and copied.
  void hiddenWord(PageBox box, String word) {
    final size = box.height * 0.8;
    if (size <= 0 || box.width <= 0) return;
    final _Run run;
    try {
      run = _drawing._run(word, size, false);
    } on UnsupportedTextException {
      return;
    }
    if (run.width <= 0) return;
    _usedFonts.add(run.font);
    _content
      ..beginText()
      ..op('Tr', [3])
      ..font(run.font.resourceName, size)
      ..op('Tz', [box.width / run.width * 100])
      ..textAt(box.left, height - box.bottom + box.height * 0.22)
      ..showGlyphHex(run.font.encodeHex(run.glyphs))
      ..op('Tz', [100])
      ..endText();
  }

  void _finish(CosDictionary fonts) {
    final bytes = _content.takeBytes();
    if (bytes.isEmpty) return;
    final cos = _drawing.document.cos, updater = _drawing._updater;
    final resources = CosDictionary({..._page.resources.entries});
    void add(String kind, Map<String, CosObject> items) {
      if (items.isEmpty) return;
      final current = cos.resolve(resources[kind]);
      resources[kind] = CosDictionary({
        if (current is CosDictionary) ...current.entries,
        ...items,
      });
    }

    add('Font', {
      for (final font in _usedFonts)
        font.resourceName: fonts[font.resourceName]!,
    });
    add('XObject', _pictures);
    add('ExtGState', _states);
    _page.dict['Resources'] = resources;

    CosReference stream(Uint8List data) => updater.addObject(
      CosStream(CosDictionary({'Length': CosInteger(data.length)}), data),
    );
    final matrix = _frame.map(ContentWriter.fmt).join(' ');
    final old = _page.dict['Contents'];
    final resolved = cos.resolve(old);
    _page.dict['Contents'] = CosArray([
      stream(latin1.encode('q\n')),
      if (resolved is CosArray)
        ...resolved.items
      else if (resolved is CosStream)
        old!,
      stream(
        (BytesBuilder(copy: false)
              ..add(latin1.encode('\nQ\nq $matrix cm\n'))
              ..add(bytes)
              ..add(latin1.encode('\nQ\n')))
            .takeBytes(),
      ),
    ]);
    updater.markChanged(_page.dict);
  }
}
