// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart' as pdfium;

import '../data/library_repository.dart';
import '../domain/library.dart';
import '../domain/page_marks.dart';
import 'ocr/line_recognizer.dart';
import 'ocr/page_reader.dart';
import 'ocr/text_reader.dart';
import 'pdf_drawing.dart';
import 'pdf_editing.dart' as edit;
import 'pdf_protect.dart' as protect;

/// Everything the person did in the page editor, applied in one go.
class PageChanges {
  const PageChanges({this.marks = const [], this.fields = const {}});
  final List<PageMark> marks;
  final Map<String, FormValue> fields;

  bool get isEmpty => marks.isEmpty && fields.isEmpty;
}

/// The person stopped a long task.
class CancelledException implements Exception {
  const CancelledException();
}

enum PictureFormat { jpeg, png }

/// Makes new PDFs from library PDFs. The source is only read: its file and
/// library entry never change, and each result is a separate document.
class DocumentTools {
  DocumentTools(this.repository, {Future<DrawingFonts> Function()? fonts})
    : _loadFonts = fonts ?? _bundledFonts;
  final LibraryRepository repository;
  final Future<DrawingFonts> Function() _loadFonts;

  static const maxSourceBytes = 64 * 1024 * 1024;

  static Future<DrawingFonts> _bundledFonts() async {
    Future<Uint8List> font(String name) async {
      final data = await rootBundle.load('assets/fonts/$name.ttf');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    }

    return DrawingFonts(
      latin: await font('IBMPlexSans-Regular'),
      latinBold: await font('IBMPlexSans-SemiBold'),
      arabic: await font('IBMPlexSansArabic-Regular'),
      arabicBold: await font('IBMPlexSansArabic-Bold'),
    );
  }

  /// The verified bytes of a library PDF that may be edited.
  Future<Uint8List> read(PaperDocument document) async {
    if (document.byteLength > maxSourceBytes) {
      throw const LibraryFormatException('PDF is too large to edit.');
    }
    await repository.verifyDocument(document);
    return repository.documentFile(document.id).readAsBytes();
  }

  /// Adds [bytes] to the library after PDFium has opened them.
  Future<PaperDocument> saveToLibrary(
    Uint8List bytes, {
    required String title,
    required int pageCount,
    String? password,
  }) async {
    if (bytes.isEmpty || bytes.length > maxImportBytes) {
      throw const LibraryFormatException('Edited PDF is too large.');
    }
    await _checked(bytes, pageCount, password: password);
    final name = title.toLowerCase().endsWith('.pdf') ? title : '$title.pdf';
    final document = await repository.importPdf(
      name: name,
      bytes: Stream.value(bytes),
    );
    await repository.updateDocument(
      document.id,
      (d) => d.copyWith(pageCount: pageCount),
    );
    return document.copyWith(pageCount: pageCount);
  }

  Future<void> _checked(
    Uint8List bytes,
    int pageCount, {
    String? password,
  }) async {
    final check = await _open(bytes, password: password);
    try {
      if (check.pages.length != pageCount) {
        throw const LibraryFormatException('Edited PDF failed checks.');
      }
    } finally {
      await check.dispose();
    }
  }

  static Future<pdfium.PdfDocument> _open(
    Uint8List bytes, {
    String? password,
  }) async {
    await pdfium.pdfrxFlutterInitialize();
    var asked = false;
    return pdfium.PdfDocument.openData(
      bytes,
      firstAttemptByEmptyPassword: password == null,
      passwordProvider: () async {
        if (asked) return null;
        asked = true;
        return password;
      },
    );
  }

  static Future<int> pageCount(Uint8List bytes) async {
    final pdf = await _open(bytes);
    try {
      return pdf.pages.length;
    } finally {
      await pdf.dispose();
    }
  }

  /// For measuring text the way it will be written.
  Future<TextShaper> textShaper() async => TextShaper(await _loadFonts());

  Future<bool> canReplaceText(Uint8List bytes, TextReplacement change) async {
    final fonts = await _loadFonts();
    return Isolate.run(() => edit.canReplaceText(bytes, change, fonts));
  }

  Future<bool> hasDigitalSignature(Uint8List bytes) =>
      Isolate.run(() => edit.hasDigitalSignature(bytes));

  Future<List<FormFieldInfo>> formFields(Uint8List bytes) =>
      Isolate.run(() => edit.readForm(bytes));

  /// Applies [changes]. Blacked-out content is really removed: what a check
  /// with PDFium still finds is replaced by a picture of the page.
  Future<Uint8List> applyChanges(Uint8List bytes, PageChanges changes) async {
    if (changes.isEmpty) {
      throw const LibraryFormatException('There is nothing to save.');
    }
    final fonts = await _loadFonts();
    final fields = changes.fields;
    final marks = [...changes.marks.where((m) => m is! BlackoutMark)];
    final areas = <int, List<PageBox>>{};
    for (final mark in changes.marks.whereType<BlackoutMark>()) {
      (areas[mark.page] ??= []).add(mark.box);
    }
    final (edited, risky) = await Isolate.run(() {
      var current = bytes;
      if (fields.isNotEmpty) current = edit.fillForm(current, fields, fonts);
      if (marks.isNotEmpty) current = edit.writeMarks(current, marks, fonts);
      return areas.isEmpty
          ? (current, <int>{})
          : edit.redactPdf(current, areas);
    });
    return areas.isEmpty ? edited : _finishBlackout(edited, areas, risky);
  }

  Future<Uint8List> _finishBlackout(
    Uint8List bytes,
    Map<int, List<PageBox>> areas,
    Set<int> risky,
  ) async {
    final flat = {...risky};
    final pictures = <int, ({int width, int height, Uint8List rgba})>{};
    final pdf = await _open(bytes);
    try {
      for (final MapEntry(key: number, value: boxes) in areas.entries) {
        final page = pdf.pages[number - 1];
        if (!flat.contains(number) && await _hasText(page, boxes)) {
          flat.add(number);
        }
        if (!flat.contains(number)) continue;
        final picture = await _render(page, 200);
        for (final box in boxes) {
          final x = picture.width / page.width;
          final y = picture.height / page.height;
          final left = (box.left * x).floor().clamp(0, picture.width);
          final right = (box.right * x).ceil().clamp(0, picture.width);
          final top = (box.top * y).floor().clamp(0, picture.height);
          final bottom = (box.bottom * y).ceil().clamp(0, picture.height);
          for (var row = top; row < bottom; row++) {
            for (var i = left; i < right; i++) {
              final at = (row * picture.width + i) * 4;
              picture.rgba
                ..[at] = 0
                ..[at + 1] = 0
                ..[at + 2] = 0
                ..[at + 3] = 255;
            }
          }
        }
        pictures[number] = picture;
      }
    } finally {
      await pdf.dispose();
    }
    if (pictures.isEmpty) return bytes;
    final result = await _flatten(bytes, pictures);
    final check = await _open(result);
    try {
      for (final MapEntry(key: number, value: boxes) in areas.entries) {
        if (await _hasText(check.pages[number - 1], boxes)) {
          throw const LibraryFormatException('Text could not be removed.');
        }
      }
    } finally {
      await check.dispose();
    }
    return result;
  }

  /// Whether the middle of any character still lies in one of [boxes].
  static Future<bool> _hasText(pdfium.PdfPage page, List<PageBox> boxes) async {
    final text = await page.loadStructuredText();
    for (final fragment in text.fragments) {
      for (final (i, rect) in fragment.charRects.indexed) {
        if (fragment.text.length > i && fragment.text[i].trim().isEmpty) {
          continue;
        }
        final shown = shownBox(rect, page);
        final x = shown.left + shown.width / 2;
        final y = shown.top + shown.height / 2;
        if (boxes.any(
          (b) => x > b.left && x < b.right && y > b.top && y < b.bottom,
        )) {
          return true;
        }
      }
    }
    return false;
  }

  /// A PDFium text box as points from the top-left of the page as shown.
  static PageBox shownBox(pdfium.PdfRect rect, pdfium.PdfPage page) {
    final shown = rect.toRect(page: page);
    return PageBox(shown.left, shown.top, shown.width, shown.height);
  }

  /// The page in shades of gray, for finding text in it.
  static Future<GrayImage> grayPage(pdfium.PdfPage page, double dpi) async {
    final picture = await _render(page, dpi);
    final gray = GrayImage(picture.width, picture.height);
    for (var p = 0; p < gray.pixels.length; p++) {
      final at = p * 4;
      gray.pixels[p] =
          (picture.rgba[at] * 77 +
              picture.rgba[at + 1] * 151 +
              picture.rgba[at + 2] * 28) >>
          8;
    }
    return gray;
  }

  static Future<({int width, int height, Uint8List rgba})> _render(
    pdfium.PdfPage page,
    double dpi,
  ) async {
    // Very large pages are drawn at a lower resolution to fit in memory.
    final scale = math.min(
      dpi / 72,
      math.sqrt(24000000 / (page.width * page.height)),
    );
    final width = math.max(1, (page.width * scale).round());
    final height = math.max(1, (page.height * scale).round());
    final image = await page.render(
      width: width,
      height: height,
      fullWidth: width.toDouble(),
      fullHeight: height.toDouble(),
      backgroundColor: 0xFFFFFFFF,
    );
    if (image == null) {
      throw const LibraryFormatException('This page could not be drawn.');
    }
    try {
      final from = image.pixels;
      final rgba = Uint8List(image.width * image.height * 4);
      for (var i = 0; i < rgba.length; i += 4) {
        rgba[i] = from[i + 2];
        rgba[i + 1] = from[i + 1];
        rgba[i + 2] = from[i];
        rgba[i + 3] = 255;
      }
      return (width: image.width, height: image.height, rgba: rgba);
    } finally {
      image.dispose();
    }
  }

  Future<Uint8List> addPageNumbers(
    Uint8List bytes,
    PageNumberOptions options,
  ) async {
    final fonts = await _loadFonts();
    return Isolate.run(() => edit.addPageNumbers(bytes, options, fonts));
  }

  Future<Uint8List> addWatermark(
    Uint8List bytes,
    WatermarkOptions options,
  ) async {
    final fonts = await _loadFonts();
    return Isolate.run(() => edit.addWatermark(bytes, options, fonts));
  }

  Future<Uint8List> compress(Uint8List bytes, CompressionLevel level) =>
      Isolate.run(() => edit.compressPdf(bytes, level));

  Future<Uint8List> addPassword(Uint8List bytes, String password) =>
      Isolate.run(() => protect.protectPdf(bytes, password));

  Future<Uint8List> fromPictures(
    List<Uint8List> pictures, {
    required edit.PicturePaper paper,
  }) => Isolate.run(() => edit.picturesToPdf(pictures, paper: paper));

  /// Draws pages as picture files, one at a time.
  Stream<Uint8List> toPictures(
    Uint8List bytes,
    List<int> pages, {
    required double dpi,
    required PictureFormat format,
  }) async* {
    final pdf = await _open(bytes);
    try {
      for (final number in pages) {
        if (number < 1 || number > pdf.pages.length) {
          throw const LibraryFormatException('Invalid page selection.');
        }
        final page = await _render(pdf.pages[number - 1], dpi);
        yield format == PictureFormat.png
            ? await _png(page)
            : await _jpeg(page);
      }
    } finally {
      await pdf.dispose();
    }
  }

  static Future<Uint8List> _jpeg(
    ({int width, int height, Uint8List rgba}) page,
  ) => Isolate.run(
    () => img.encodeJpg(
      img.Image.fromBytes(
        width: page.width,
        height: page.height,
        bytes: page.rgba.buffer,
        numChannels: 4,
      ),
      quality: 90,
    ),
  );

  static Future<Uint8List> _png(
    ({int width, int height, Uint8List rgba}) page,
  ) async {
    final ready = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      page.rgba,
      page.width,
      page.height,
      ui.PixelFormat.rgba8888,
      ready.complete,
    );
    final image = await ready.future;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) {
        throw const LibraryFormatException('This page could not be drawn.');
      }
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  }

  /// Reads the text of pages that are only pictures and puts it, invisibly,
  /// over them so it can be searched and copied. Pages that already have text
  /// are left alone. Returns null when no page needed it or nothing was read.
  Future<({Uint8List bytes, int pages, String text})?> makeSearchable(
    Uint8List bytes, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
    Future<TextReader> Function()? startReader,
  }) async {
    final pdf = await _open(bytes);
    final words = <int, List<(PageBox, String)>>{};
    final text = StringBuffer();
    TextReader? reader;
    void checkCancelled() {
      if (isCancelled?.call() ?? false) throw const CancelledException();
    }

    try {
      final count = pdf.pages.length;
      for (var i = 0; i < count; i++) {
        checkCancelled();
        onProgress?.call(i / count);
        final page = pdf.pages[i];
        final existing = await page.loadText();
        if ((existing?.fullText.trim().length ?? 0) > 20) continue;
        final gray = await grayPage(page, 250);
        checkCancelled();
        final active = reader ??= await (startReader ?? TextReader.start)();
        // Reading a page takes seconds; stop in the middle when asked to.
        final watch = Timer.periodic(const Duration(milliseconds: 200), (_) {
          if (isCancelled?.call() ?? false) active.close();
        });
        final List<OcrLine> lines;
        try {
          lines = await active.read(
            gray,
            progress: (v) => onProgress?.call((i + v) / count),
          );
        } on StateError {
          checkCancelled();
          rethrow;
        } finally {
          watch.cancel();
        }
        final x = page.width / gray.width, y = page.height / gray.height;
        final found = [
          for (final line in lines)
            for (final w in line.words)
              (
                PageBox(
                  w.left * x,
                  w.top * y,
                  (w.right - w.left) * x,
                  (w.bottom - w.top) * y,
                ),
                w.text,
              ),
        ];
        if (found.isEmpty) continue;
        words[i + 1] = found;
        text
          ..writeAll([for (final line in lines) line.text], '\n')
          ..write('\n\n');
      }
    } finally {
      reader?.close();
      await pdf.dispose();
    }
    if (words.isEmpty) return null;
    final fonts = await _loadFonts();
    final result = await _hide(bytes, words, fonts);
    return (bytes: result, pages: words.length, text: text.toString().trim());
  }

  // Separate functions, so that only these values are sent to the isolate.
  static Future<Uint8List> _hide(
    Uint8List bytes,
    Map<int, List<(PageBox, String)>> words,
    DrawingFonts fonts,
  ) => Isolate.run(() => edit.addHiddenText(bytes, words, fonts));

  static Future<Uint8List> _flatten(
    Uint8List bytes,
    Map<int, ({int width, int height, Uint8List rgba})> pictures,
  ) => Isolate.run(() => edit.replacePagesWithPictures(bytes, pictures));
}
