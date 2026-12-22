// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf_cos/pdf_cos.dart';
import 'package:pdf_document/pdf_document.dart';

import '../domain/library.dart';
import '../domain/page_marks.dart';
import 'pdf_drawing.dart';

// Every function here takes the bytes of a PDF and returns the bytes of a new
// one. They use no plugins and no files, so they can run in another isolate.

PdfDocument _open(Uint8List bytes) {
  final PdfDocument document;
  try {
    document = PdfDocument.open(bytes);
  } on CosPasswordException {
    throw const LibraryFormatException('Protected PDFs cannot be edited.');
  } on Object {
    throw const LibraryFormatException('This PDF cannot be edited.');
  }
  if (document.cos.isEncrypted) {
    throw const LibraryFormatException('Protected PDFs cannot be edited.');
  }
  return document;
}

void _checkPage(PdfDocument document, int page) {
  if (page < 1 || page > document.pageCount) {
    throw const LibraryFormatException('Invalid page selection.');
  }
}

/// True when the PDF carries a certificate signature, which any edit breaks.
bool hasDigitalSignature(Uint8List bytes) {
  try {
    final form = PdfAcroForm.of(PdfDocument.open(bytes));
    return form != null &&
        form.fields.any(
          (f) =>
              f.type == PdfFieldType.signature &&
              form.document.cos.resolve(f.inherited('V')) is CosDictionary,
        );
  } on Object {
    return false;
  }
}

/// Adds [marks] and applies text replacements. Blackouts are not applied
/// here; see [redactPdf].
Uint8List writeMarks(
  Uint8List bytes,
  List<PageMark> marks,
  DrawingFonts fonts,
) {
  if (marks.isEmpty) {
    throw const LibraryFormatException('There is nothing to add.');
  }
  var document = _open(bytes);
  for (final mark in marks) {
    _checkPage(document, mark.page);
    if (!mark.box.isValid) {
      throw const LibraryFormatException('Invalid position on the page.');
    }
  }
  final redraw = <_Redraw>[];
  var current = bytes;
  for (final change in marks.whereType<TextReplacement>()) {
    final (next, drawn) = _replace(document, change);
    if (drawn != null) redraw.add(drawn);
    current = next;
    document = PdfDocument.open(current);
  }
  final drawing = PdfDrawing(document, fonts);
  for (final r in redraw) {
    final page = drawing.page(r.page);
    var size = r.size;
    final width = drawing.measure(r.text, size, bold: r.bold);
    final room = r.rtl ? r.right - 4 : page.width - r.left - 4;
    if (width > room && room > 0) size *= room / width;
    page.line(
      r.text,
      x: r.rtl ? r.right - drawing.measure(r.text, size, bold: r.bold) : r.left,
      baseline: r.baseline,
      size: size,
      color: r.color,
      bold: r.bold,
    );
  }
  for (final mark in marks) {
    final page = drawing.page(mark.page);
    switch (mark) {
      case TextMark():
        if (mark.text.length > TextMark.maxLength) {
          throw const LibraryFormatException('The text is too long.');
        }
        page.text(
          mark.text,
          left: mark.box.left,
          top: mark.box.top,
          size: mark.size,
          boxWidth: mark.box.width,
          color: mark.color,
          bold: mark.bold,
        );
      case ImageMark():
        page.picture(mark.box, mark.bytes);
      case SignatureMark():
        page.signature(mark.box, mark.signature);
      case TextReplacement() || BlackoutMark():
        break;
    }
  }
  return drawing.save();
}

class _Redraw {
  const _Redraw(
    this.page,
    this.text,
    this.left,
    this.right,
    this.baseline,
    this.size,
    this.color,
    this.rtl,
    this.bold,
  );
  final int page;
  final String text;
  final double left, right, baseline, size;
  final int color;
  final bool rtl, bold;
}

/// This text is drawn in a way that cannot be changed in place.
class FixedTextException extends LibraryFormatException {
  const FixedTextException() : super('This text cannot be edited.');
}

(Uint8List, _Redraw?) _replace(PdfDocument document, TextReplacement change) {
  final index = change.page - 1;
  final frame = PdfDrawing.frames(document).page(change.page);
  final area = frame.toPage(change.box);
  final elements = PdfPageElements.of(document, index);
  final hits = <PdfContentElement>[];
  var outside = 0;
  for (final element in elements.elements) {
    if (element.kind != PdfElementKind.text || element.textPlacement == null) {
      continue;
    }
    final glyphs = element.textGlyphs;
    if (glyphs.isEmpty) continue;
    final inside = glyphs
        .where((g) => area.contains(g.center.$1, g.center.$2))
        .length;
    if (inside == 0) continue;
    hits.add(element);
    outside += glyphs.length - inside;
  }
  if (hits.isEmpty) throw const FixedTextException();

  // Keep the document's own font when it has the letters.
  final original = change.original.trim(), text = change.text.trim();
  if (hits.length == 1 && original.isNotEmpty && text.isNotEmpty) {
    final editor = PdfEditor(document);
    try {
      if (editor.replaceElementText(elements, hits.single, original, text) ==
          1) {
        return (editor.save(), null);
      }
    } on Object {
      // Fall through to drawing the text again.
    }
    if (editor.hasChanges) throw const FixedTextException();
  }
  if (outside > 1) throw const FixedTextException();

  final first = hits.first, placement = first.textPlacement!;
  final m = placement.matrix.concat(first.ctm);
  final scale = math.sqrt(m.c * m.c + m.d * m.d);
  final (x0, y0) = m.apply(0, 0);
  final (x1, y1) = m.apply(1, 0);
  final start = frame.toShown(PdfRect(x0, y0, x0, y0));
  final next = frame.toShown(PdfRect(x1, y1, x1, y1));
  if ((next.top - start.top).abs() > (next.left - start.left).abs() * 0.05 ||
      next.left < start.left) {
    throw const FixedTextException();
  }
  final editor = PdfEditor(document)
    ..deleteElements(elements, [for (final e in hits) e.id]);
  final size = placement.fontSize.abs() * scale;
  return (
    editor.save(),
    text.isEmpty
        ? null
        : _Redraw(
            change.page,
            text.replaceAll('\n', ' '),
            change.box.left,
            change.box.right,
            start.top,
            size,
            _colorAt(elements.operations, first.start),
            RegExp('[\u0590-\u08FF\uFB1D-\uFEFC]').hasMatch(text),
            _isBold(document, index, elements.operations, first.start),
          ),
  );
}

/// Whether the font in effect at operation [end] calls itself bold.
bool _isBold(
  PdfDocument document,
  int page,
  List<ContentOperation> operations,
  int end,
) {
  final name = operations
      .take(end + 1)
      .where((op) => op.operator == 'Tf')
      .map((op) => op.operands.firstOrNull)
      .lastOrNull;
  if (name is! CosName) return false;
  final cos = document.cos;
  final fonts = cos.resolve(document.page(page).resources['Font']);
  if (fonts is! CosDictionary) return false;
  final font = cos.resolve(fonts[name.value]);
  if (font is! CosDictionary) return false;
  final base = cos.resolve(font['BaseFont']);
  return base is CosName &&
      RegExp('bold|black|heavy', caseSensitive: false).hasMatch(base.value);
}

/// The fill colour in effect at operation [end], as 0xRRGGBB.
int _colorAt(List<ContentOperation> operations, int end) {
  var color = 0;
  final saved = <int>[];
  int channel(double v) => (v.clamp(0.0, 1.0) * 255).round();
  for (final op in operations.take(end)) {
    final n = [
      for (final o in op.operands)
        if (o is CosInteger) o.value.toDouble() else if (o is CosReal) o.value,
    ];
    switch (op.operator) {
      case 'q':
        saved.add(color);
      case 'Q':
        if (saved.isNotEmpty) color = saved.removeLast();
      case 'g' || 'rg' || 'k' || 'sc' || 'scn':
        final rgb = switch (n.length) {
          1 => [n[0], n[0], n[0]],
          3 => n,
          4 => [for (var i = 0; i < 3; i++) (1 - n[i]) * (1 - n[3])],
          _ => null,
        };
        if (rgb != null) {
          color =
              channel(rgb[0]) << 16 | channel(rgb[1]) << 8 | channel(rgb[2]);
        }
    }
  }
  return color;
}

/// Whether the text under [change] can be replaced.
bool canReplaceText(
  Uint8List bytes,
  TextReplacement change,
  DrawingFonts fonts,
) {
  try {
    writeMarks(bytes, [change], fonts);
    return true;
  } on FixedTextException {
    return false;
  }
}

/// The fields of a form that can be filled in, in page order.
List<FormFieldInfo> readForm(Uint8List bytes) {
  final document = _open(bytes);
  final form = PdfAcroForm.of(document);
  if (form == null || form.isDynamicXfa) return const [];
  final frames = <int, PageDrawing>{};
  final empty = PdfDrawing.frames(document);
  final result = <FormFieldInfo>[];
  for (final field in form.fields) {
    if (field.isReadOnly) continue;
    final kind = switch (field.type) {
      PdfFieldType.text when !field.isPassword => FormFieldKind.text,
      PdfFieldType.checkBox => FormFieldKind.checkBox,
      PdfFieldType.radioGroup => FormFieldKind.radio,
      PdfFieldType.comboBox => FormFieldKind.dropDown,
      PdfFieldType.listBox => FormFieldKind.list,
      _ => null,
    };
    if (kind == null) continue;
    final places = <FormFieldPlace>[];
    for (var i = 0; i < field.widgets.length; i++) {
      final page = field.widgetPageIndex(i), rect = field.widgetRect(i);
      if (page < 0 || rect == null || rect.width <= 0 || rect.height <= 0) {
        continue;
      }
      final frame = frames.putIfAbsent(page, () => empty.page(page + 1));
      places.add(
        FormFieldPlace(page + 1, frame.toShown(rect), field.widgetOnState(i)),
      );
    }
    if (places.isEmpty) continue;
    final tip = document.cos.resolve(field.inherited('TU'));
    result.add(
      FormFieldInfo(
        name: field.name,
        label: tip is CosString && tip.text.trim().isNotEmpty
            ? tip.text.trim()
            : field.name.split('.').last,
        kind: kind,
        places: places,
        value: field.value ?? '',
        checked: field.isChecked,
        selected: kind == FormFieldKind.radio
            ? [if (field.value != null && field.value != 'Off') field.value!]
            : field.values,
        options: field.options,
        multiline: field.isMultiline,
        maxLength: field.maxLength,
        multiple: field.isMultiSelect,
        required: field.isRequired,
        editable: field.flags & PdfFormField.editFlag != 0,
      ),
    );
  }
  result.sort((a, b) {
    final p = a.places.first, q = b.places.first;
    if (p.page != q.page) return p.page - q.page;
    if ((p.box.top - q.box.top).abs() > 6) {
      return p.box.top.compareTo(q.box.top);
    }
    return p.box.left.compareTo(q.box.left);
  });
  return result;
}

/// Fills in form fields. The form stays editable in the new file.
Uint8List fillForm(
  Uint8List bytes,
  Map<String, FormValue> values,
  DrawingFonts fonts,
) {
  final document = _open(bytes);
  final form = PdfAcroForm.of(document);
  if (form == null || values.isEmpty) {
    throw const LibraryFormatException('There is nothing to fill in.');
  }
  final editor = PdfEditor(document);
  final redraw = <String, String>{};
  for (final MapEntry(key: name, value: value) in values.entries) {
    final field = form.fieldNamed(name);
    if (field == null) {
      throw const LibraryFormatException('A form field is missing.');
    }
    try {
      switch (field.type) {
        case PdfFieldType.text:
          editor.setTextValue(field, value.text ?? '');
          redraw[name] = field.value ?? '';
        case PdfFieldType.checkBox:
          editor.setCheckBoxValue(field, value.checked ?? false);
        case PdfFieldType.radioGroup:
          editor.setRadioValue(field, value.choices?.firstOrNull ?? 'Off');
        case PdfFieldType.comboBox || PdfFieldType.listBox:
          final choices = value.choices ?? const [];
          editor.setChoiceValues(field, choices);
          if (field.type == PdfFieldType.comboBox && choices.isNotEmpty) {
            redraw[name] = field.options
                .firstWhere(
                  (o) => o.$1 == choices.first || o.$2 == choices.first,
                  orElse: () => (choices.first, choices.first),
                )
                .$2;
          }
        default:
          throw const LibraryFormatException('This field cannot be filled in.');
      }
    } on ArgumentError {
      throw const LibraryFormatException('This field cannot be filled in.');
    }
  }
  final saved = editor.save();
  // Standard PDF fonts have no Arabic, so draw those values ourselves.
  redraw.removeWhere((_, text) => text.runes.every((r) => r < 0x100));
  if (redraw.isEmpty) return saved;
  final filled = PdfDocument.open(saved);
  final drawing = PdfDrawing(filled, fonts);
  final fields = PdfAcroForm.of(filled)!;
  for (final MapEntry(key: name, value: text) in redraw.entries) {
    final field = fields.fieldNamed(name)!;
    for (final (i, widget) in field.widgets.indexed) {
      final rect = field.widgetRect(i);
      if (rect == null) continue;
      drawing.fieldAppearance(
        widget,
        rect,
        text,
        multiline: field.isMultiline,
        size: field.appearanceFontSize,
        color: field.appearanceColor ?? 0,
      );
    }
  }
  return drawing.save();
}

Uint8List addPageNumbers(
  Uint8List bytes,
  PageNumberOptions options,
  DrawingFonts fonts,
) {
  final document = _open(bytes);
  _checkPage(document, options.firstPage);
  if (options.startAt < 0 || options.startAt > 100000) {
    throw const LibraryFormatException('Invalid page number.');
  }
  final drawing = PdfDrawing(document, fonts);
  for (var n = options.firstPage; n <= document.pageCount; n++) {
    final page = drawing.page(n);
    final label = options.label(n, document.pageCount);
    final width = drawing.measure(label, options.size);
    const edge = 28.0;
    page.line(
      label,
      x: switch (options.place.column) {
        0 => edge,
        1 => (page.width - width) / 2,
        _ => page.width - edge - width,
      },
      baseline: options.place.isTop
          ? edge + options.size * 0.7
          : page.height - edge,
      size: options.size,
      color: 0x333333,
    );
  }
  return drawing.save();
}

Uint8List addWatermark(
  Uint8List bytes,
  WatermarkOptions options,
  DrawingFonts fonts,
) {
  final text = options.text.trim();
  if (text.isEmpty ||
      text.length > WatermarkOptions.maxLength ||
      text.contains('\n') ||
      !(options.opacity > 0 && options.opacity <= 1)) {
    throw const LibraryFormatException('Invalid watermark.');
  }
  final document = _open(bytes);
  final drawing = PdfDrawing(document, fonts);
  for (var n = 1; n <= document.pageCount; n++) {
    drawing.page(n).watermark(options);
  }
  return drawing.save();
}

/// Makes a smaller copy, or returns the same bytes when none was found.
Uint8List compressPdf(Uint8List bytes, CompressionLevel level) {
  final document = _open(bytes);
  final result = PdfCompressor.optimize(
    document,
    options: PdfCompressionOptions(
      allowInvalidateSignatures: true,
      targetDpi: switch (level) {
        CompressionLevel.lossless => null,
        CompressionLevel.balanced => 150,
        CompressionLevel.smallest => 96,
      },
      jpegQuality: level == CompressionLevel.smallest ? 60 : 78,
    ),
  );
  return result.bytes.length < bytes.length ? result.bytes : bytes;
}

/// Paper used when turning pictures into a PDF.
enum PicturePaper { a4, letter, fit }

/// One page per picture (JPEG or PNG).
Uint8List picturesToPdf(
  List<Uint8List> pictures, {
  PicturePaper paper = PicturePaper.a4,
  double margin = 0,
}) {
  if (pictures.isEmpty) {
    throw const LibraryFormatException('Choose at least one picture.');
  }
  try {
    final images = [for (final p in pictures) PdfEmbeddableImage.decode(p)];
    if (paper == PicturePaper.fit) {
      return PdfImageDocument.fromImages(images, dpi: 150);
    }
    final size = paper == PicturePaper.a4 ? PdfPageSize.a4 : PdfPageSize.letter;
    final parts = [
      for (final image in images)
        PdfImageDocument.fromImages(
          [image],
          pageSize: image.width > image.height ? size.landscape : size.portrait,
          margin: margin,
        ),
    ];
    return parts.length == 1 ? parts.single : PdfMerger.merge(parts);
  } on LibraryFormatException {
    rethrow;
  } on Object {
    throw const LibraryFormatException('This picture cannot be used.');
  }
}

/// Removes everything under [areas] (by 1-based page) from the file. Returns
/// the new bytes and the pages that must still be turned into pictures,
/// because they draw in ways that cannot be taken apart safely.
(Uint8List, Set<int>) redactPdf(
  Uint8List bytes,
  Map<int, List<PageBox>> areas,
) {
  final document = _open(bytes);
  if (areas.values.every((a) => a.isEmpty)) {
    throw const LibraryFormatException('Mark something to remove first.');
  }
  final frames = PdfDrawing.frames(document);
  final editor = PdfEditor(document);
  final risky = <int>{};
  for (final MapEntry(key: page, value: boxes) in areas.entries) {
    if (boxes.isEmpty) continue;
    _checkPage(document, page);
    if (boxes.any((b) => !b.isValid)) {
      throw const LibraryFormatException('Invalid position on the page.');
    }
    if (_hardToRedact(document, document.page(page - 1).resources)) {
      risky.add(page);
    }
    for (final box in boxes) {
      editor.addRedaction(page - 1, [frames.page(page).toPage(box)]);
    }
  }
  return (editor.applyRedactions(), risky);
}

/// Whether drawing instructions hide content that a burn does not reach:
/// tiling patterns and fonts whose letters are small drawings.
bool _hardToRedact(
  PdfDocument document,
  CosDictionary resources, [
  Set<CosObject>? seen,
]) {
  final visited = seen ?? Set<CosObject>.identity();
  if (!visited.add(resources)) return false;
  final cos = document.cos;
  Iterable<CosObject> items(String kind) {
    final group = cos.resolve(resources[kind]);
    return group is CosDictionary
        ? group.entries.values.map(cos.resolve)
        : const [];
  }

  if (items('Pattern').any((p) => p is CosStream)) return true;
  if (items('Font').any(
    (f) =>
        f is CosDictionary &&
        cos.resolve(f['Subtype']) == const CosName('Type3'),
  )) {
    return true;
  }
  for (final object in items('XObject')) {
    if (object is! CosStream) continue;
    final nested = cos.resolve(object.dictionary['Resources']);
    if (nested is CosDictionary && _hardToRedact(document, nested, visited)) {
      return true;
    }
  }
  return false;
}

/// Swaps whole pages for pictures of themselves, leaving nothing else of them
/// in the file. Pictures are 8-bit RGBA of the page as shown.
Uint8List replacePagesWithPictures(
  Uint8List bytes,
  Map<int, ({int width, int height, Uint8List rgba})> pictures,
) => PdfEditor(_open(bytes)).replacePagesWithImages({
  for (final MapEntry(key: page, value: p) in pictures.entries)
    page - 1: PdfPageRaster(width: p.width, height: p.height, rgba: p.rgba),
});

/// Adds invisible, searchable words over scanned pages.
Uint8List addHiddenText(
  Uint8List bytes,
  Map<int, List<(PageBox, String)>> words,
  DrawingFonts fonts,
) {
  final document = _open(bytes);
  final drawing = PdfDrawing(document, fonts);
  for (final MapEntry(key: page, value: items) in words.entries) {
    _checkPage(document, page);
    for (final (box, word) in items) {
      drawing.page(page).hiddenWord(box, word);
    }
  }
  return drawing.save();
}
