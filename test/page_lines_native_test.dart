// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:io';
import 'dart:typed_data';

import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/domain/line_focus.dart';
import 'package:cave_paper/services/document_tools.dart';
import 'package:cave_paper/services/ocr/page_reader.dart' show rotate;
import 'package:cave_paper/services/page_lines.dart';
import 'package:cave_paper/services/pdf_editing.dart' show PicturePaper;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';

import 'editing_fixtures.dart';

const _english =
    'Reading one line at a time helps the eye stay in place on a dense page '
    'and keeps the lines around it from pulling attention away again.';
const _arabic =
    'قراءة سطر واحد في كل مرة تساعد العين على البقاء في مكانها داخل الصفحة '
    'المزدحمة وتمنع الأسطر المجاورة من تشتيت الانتباه مرة أخرى.';

Future<Uint8List> _page({bool arabic = false, bool columns = false}) {
  final font = pw.Font.ttf(
    ByteData.sublistView(
      File(
        'assets/fonts/${arabic ? 'IBMPlexSansArabic' : 'IBMPlexSans'}'
        '-Regular.ttf',
      ).readAsBytesSync(),
    ),
  );
  final text = List.filled(4, arabic ? _arabic : _english).join(' ');
  pw.Widget block() => pw.Text(
    text,
    style: pw.TextStyle(font: font, fontSize: 12, lineSpacing: 5),
  );
  final document = pw.Document()
    ..addPage(
      pw.Page(
        pageFormat: pdf.PdfPageFormat.a4,
        textDirection: arabic ? pw.TextDirection.rtl : pw.TextDirection.ltr,
        build: (_) => columns
            ? pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Expanded(child: block()),
                  pw.SizedBox(width: 24),
                  pw.Expanded(child: block()),
                ],
              )
            : block(),
      ),
    );
  return document.save();
}

void main() {
  final skip = Platform.environment['PDFIUM_PATH'] == null
      ? 'Set PDFIUM_PATH to the native library for this headless test.'
      : null;
  late Directory folder;
  late DocumentTools tools;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    folder = await Directory.systemTemp.createTemp('paper-page-lines-');
    if (skip == null) await pdfrxInitialize(tmpPath: folder.path);
    tools = DocumentTools(
      LibraryRepository(Directory('${folder.path}/library')),
      fonts: () async => testFonts(),
    );
  });
  tearDown(() => folder.delete(recursive: true));

  Future<T> on<T>(Uint8List bytes, Future<T> Function(PdfPage page) use) async {
    final document = await PdfDocument.openData(bytes);
    try {
      return await use(document.pages.first);
    } finally {
      await document.dispose();
    }
  }

  Future<Uint8List> picture(Uint8List bytes) async =>
      (await on(bytes, (page) async {
        final gray = await DocumentTools.grayPage(page, 150);
        return img.encodePng(
          img.Image.fromBytes(
            width: gray.width,
            height: gray.height,
            bytes: gray.pixels.buffer,
            numChannels: 1,
          ),
        );
      }));

  void expectEven(PageLines page) {
    expect(page.plain, isFalse);
    expect(page.lines.length, greaterThan(5));
    for (var i = 1; i < page.lines.length; i++) {
      expect(page.lines[i].middle, greaterThan(page.lines[i - 1].middle + 10));
    }
  }

  for (final arabic in [false, true]) {
    final name = arabic ? 'Arabic' : 'English';
    test('a scanned $name page has the same lines as its text', () async {
      final bytes = await _page(arabic: arabic);
      final text = await on(bytes, (page) => findPageLines(page, rtl: false));
      expectEven(text);
      final scan = await tools.fromPictures([
        await picture(bytes),
      ], paper: PicturePaper.a4);
      final found = await on(scan, (page) => findPageLines(page, rtl: arabic));
      expectEven(found);
      expect(found.lines, hasLength(text.lines.length));
      for (final (i, line) in found.lines.indexed) {
        expect(line.middle, closeTo(text.lines[i].middle, 5));
      }
    }, skip: skip);

    test('$name columns are read in order', () async {
      final page = await on(
        await _page(arabic: arabic, columns: true),
        (page) => findPageLines(page, rtl: !arabic),
      );
      final half = page.lines.length ~/ 2;
      expect(page.lines.length, half * 2);
      expect(page.lines.first.clear.width, lessThan(page.width * 0.6));
      for (final (i, line) in page.lines.indexed) {
        final onLeft = line.box.left < page.width / 2 - 20;
        expect(onLeft, (i < half) != arabic, reason: 'line $i');
      }
    }, skip: skip);
  }

  test('a crooked scan gives tilted lines', () async {
    final straight = await on(
      await _page(),
      (page) => DocumentTools.grayPage(page, 150),
    );
    const angle = 0.05;
    final flat = findImageLines(straight, 595, 842);
    final tilted = findImageLines(rotate(straight, angle), 595, 842);
    expect(tilted.slope, closeTo(angle, 0.01));
    expect(tilted.lines, hasLength(flat.lines.length));
    expectEven(tilted);
  }, skip: skip);

  test('a photo gets even steps and a blank page no lines', () async {
    final photo = img.Image(width: 600, height: 800);
    for (final p in photo) {
      p.setRgb(p.x * 255 ~/ 600, 120, p.y * 255 ~/ 800);
    }
    final blank = img.Image(width: 600, height: 800)
      ..clear(img.ColorRgb8(255, 255, 255));
    final shown = await on(
      await tools.fromPictures([img.encodePng(photo)], paper: PicturePaper.a4),
      (page) => findPageLines(page, rtl: false),
    );
    expect(shown.plain, isTrue);
    final empty = await on(
      await tools.fromPictures([img.encodePng(blank)], paper: PicturePaper.a4),
      (page) => findPageLines(page, rtl: false),
    );
    expect(empty.lines, isEmpty);
    expect(empty.plain, isFalse);
  }, skip: skip);
}
