import 'dart:convert';
import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:pdfium_dart/pdfium_dart.dart' as native;
import 'package:pdfrx/pdfrx.dart';

import '../data/library_repository.dart';
import '../domain/library.dart';
import 'page_copy.dart';

/// Writes app-local highlights and notes into a new PDF as standard
/// annotations, so other readers can show them. The library copy is only read.
/// Rewriting a signed PDF invalidates its signature; the UI must say so.
class AnnotatedCopy {
  static const _noteSize = 20.0;
  static const _noteStep = 26.0;
  static const _noteMargin = 12.0;

  Future<Uint8List> create({
    required LibraryRepository repository,
    required PaperDocument document,
  }) async {
    if (document.notes.isEmpty) {
      throw const LibraryFormatException('There are no notes to add.');
    }
    if (document.byteLength > PageCopy.maxBytes) {
      throw const LibraryFormatException('PDF is too large for copying.');
    }
    await repository.verifyDocument(document);
    final source = await PdfDocument.openFile(
      repository.documentFile(document.id).path,
      passwordProvider: () async => null,
    );
    try {
      if (source.isEncrypted) {
        throw const LibraryFormatException('Protected PDFs cannot be copied.');
      }
      final pageCount = source.pages.length;
      if (document.notes.any((note) => note.page > pageCount)) {
        throw const LibraryFormatException('A note refers to a missing page.');
      }
      await source.useNativeDocumentHandle((handle) {
        final pdfium = native.getPdfium(modulePath: Pdfrx.pdfiumModulePath);
        final pdf = native.FPDF_DOCUMENT.fromAddress(handle);
        final byPage = <int, List<PaperNote>>{};
        for (final note in document.notes) {
          byPage.putIfAbsent(note.page, () => []).add(note);
        }
        for (final MapEntry(key: page, value: notes) in byPage.entries) {
          _annotatePage(pdfium, pdf, page, notes);
        }
      });
      final bytes = await source.encodePdf();
      if (bytes.isEmpty || bytes.length > PageCopy.maxBytes) {
        throw const LibraryFormatException('Copy exceeds size limits.');
      }
      final check = await PdfDocument.openData(bytes);
      try {
        if (check.pages.length != pageCount) {
          throw const LibraryFormatException('Copy validation failed.');
        }
      } finally {
        await check.dispose();
      }
      await repository.verifyDocument(document);
      return bytes;
    } finally {
      await source.dispose();
    }
  }

  static void _annotatePage(
    native.PDFium pdfium,
    native.FPDF_DOCUMENT pdf,
    int pageNumber,
    List<PaperNote> notes,
  ) => using((arena) {
    final page = pdfium.FPDF_LoadPage(pdf, pageNumber - 1);
    if (page == nullptr) {
      throw const LibraryFormatException('A page could not be opened.');
    }
    try {
      final box = arena<native.FS_RECTF>();
      _check(pdfium.FPDF_GetPageBoundingBox(page, box));
      // Stored geometry is relative to the visible page, not the media box.
      final left = box.ref.left, bottom = box.ref.bottom, top = box.ref.top;
      final rows = max(1, (top - bottom - 2 * _noteMargin) ~/ _noteStep);
      var pageNotes = 0;
      for (final note in notes) {
        final highlight = note.boxes.isNotEmpty;
        final annotation = pdfium.FPDFPage_CreateAnnot(
          page,
          highlight ? native.FPDF_ANNOT_HIGHLIGHT : native.FPDF_ANNOT_TEXT,
        );
        if (annotation == nullptr) {
          throw const LibraryFormatException('A note could not be added.');
        }
        try {
          _check(
            pdfium.FPDFAnnot_SetColor(
              annotation,
              native.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color,
              0xFF,
              0xC9,
              0x40,
              highlight ? 0x80 : 0xFF,
            ),
          );
          final rect = arena<native.FS_RECTF>();
          if (highlight) {
            for (final b in note.boxes) {
              final quad = arena<native.FS_QUADPOINTSF>();
              // Order used by PDF readers: top pair first, then bottom pair.
              quad.ref
                ..x1 = left + b.left
                ..y1 = bottom + b.top
                ..x2 = left + b.right
                ..y2 = bottom + b.top
                ..x3 = left + b.left
                ..y3 = bottom + b.bottom
                ..x4 = left + b.right
                ..y4 = bottom + b.bottom;
              _check(pdfium.FPDFAnnot_AppendAttachmentPoints(annotation, quad));
            }
            rect.ref
              ..left = left + note.boxes.map((b) => b.left).reduce(min)
              ..right = left + note.boxes.map((b) => b.right).reduce(max)
              ..top = bottom + note.boxes.map((b) => b.top).reduce(max)
              ..bottom = bottom + note.boxes.map((b) => b.bottom).reduce(min);
          } else {
            // Page notes have no position: list them down the page's left edge.
            final x = left + _noteMargin + (pageNotes ~/ rows) * _noteStep;
            final y = top - _noteMargin - (pageNotes % rows) * _noteStep;
            pageNotes++;
            rect.ref
              ..left = x
              ..right = x + _noteSize
              ..top = y
              ..bottom = y - _noteSize;
          }
          _check(pdfium.FPDFAnnot_SetRect(annotation, rect));
          _check(
            pdfium.FPDFAnnot_SetFlags(annotation, native.FPDF_ANNOT_FLAG_PRINT),
          );
          _setText(pdfium, annotation, 'Contents', note.text, arena);
          _setText(pdfium, annotation, 'NM', note.id, arena);
          _setText(pdfium, annotation, 'M', _date(note.createdAt), arena);
        } finally {
          pdfium.FPDFPage_CloseAnnot(annotation);
        }
      }
    } finally {
      pdfium.FPDF_ClosePage(page);
    }
  });

  static void _setText(
    native.PDFium pdfium,
    native.FPDF_ANNOTATION annotation,
    String key,
    String value,
    Arena arena,
  ) {
    final name = arena<Uint8>(key.length + 1);
    name.asTypedList(key.length + 1).setAll(0, [...ascii.encode(key), 0]);
    final units = value.codeUnits;
    final text = arena<Uint16>(units.length + 1);
    text.asTypedList(units.length + 1).setAll(0, [...units, 0]);
    _check(
      pdfium.FPDFAnnot_SetStringValue(annotation, name.cast(), text.cast()),
    );
  }

  static String _date(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    final t = time.toUtc();
    return 'D:${t.year.toString().padLeft(4, '0')}${two(t.month)}${two(t.day)}'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}Z';
  }

  static void _check(int result) {
    if (result == 0) {
      throw const LibraryFormatException('A note could not be added.');
    }
  }
}
