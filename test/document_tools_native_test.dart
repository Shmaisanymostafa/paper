// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:io';
import 'dart:typed_data';

import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/domain/page_marks.dart';
import 'package:cave_paper/services/document_tools.dart';
import 'package:cave_paper/services/ocr/text_reader.dart';
import 'package:cave_paper/services/pdf_editing.dart' show PicturePaper;
import 'package:cave_paper/ui/mark_editor_screen.dart' show groupLines;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';

import 'editing_fixtures.dart';

void main() {
  final skip = Platform.environment['PDFIUM_PATH'] == null
      ? 'Set PDFIUM_PATH to the native library for this headless test.'
      : null;
  late Directory folder;
  late LibraryRepository repository;
  late DocumentTools tools;
  final sample = samplePdf();

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    folder = await Directory.systemTemp.createTemp('paper-tools-');
    if (skip == null) await pdfrxInitialize(tmpPath: folder.path);
    repository = LibraryRepository(Directory('${folder.path}/library'));
    tools = DocumentTools(repository, fonts: () async => testFonts());
  });
  tearDown(() => folder.delete(recursive: true));

  Future<PdfDocument> open(Uint8List bytes, [String? password]) =>
      PdfDocument.openData(
        bytes,
        firstAttemptByEmptyPassword: password == null,
        passwordProvider: () async => password,
      );

  Future<String> text(Uint8List bytes, [int page = 1]) async {
    final pdf = await open(bytes);
    try {
      return (await pdf.pages[page - 1].loadStructuredText()).fullText;
    } finally {
      await pdf.dispose();
    }
  }

  /// The share of dark and coloured pixels in part of a page.
  Future<double> ink(Uint8List bytes, PageBox box, {int page = 1}) async {
    final pdf = await open(bytes);
    try {
      final p = pdf.pages[page - 1];
      final image = (await p.render(
        width: p.width.round(),
        height: p.height.round(),
        fullWidth: p.width,
        fullHeight: p.height,
        backgroundColor: 0xFFFFFFFF,
      ))!;
      var dark = 0, all = 0;
      for (var y = box.top.ceil(); y < box.bottom; y++) {
        for (var x = box.left.ceil(); x < box.right; x++) {
          final at = (y * image.width + x) * 4;
          all++;
          if (image.pixels[at + 1] < 120) dark++;
        }
      }
      image.dispose();
      return dark / all;
    } finally {
      await pdf.dispose();
    }
  }

  test('text, pictures and signatures show up and can be found', () async {
    final stamp = img.Image(width: 40, height: 20);
    img.fill(stamp, color: img.ColorRgb8(200, 0, 0));
    final signature = Signature(
      id: 'signature1',
      aspectRatio: 3,
      weight: 0.1,
      strokes: const [
        [0, 1, 0.5, 0, 1, 1],
      ],
    );
    final result = await tools.applyChanges(
      sample,
      PageChanges(
        marks: [
          const TextMark(
            1,
            PageBox(50, 400, 200, 60),
            text: 'Approved today\nمرحبا بالعالم',
            size: 20,
          ),
          ImageMark(1, const PageBox(300, 400, 80, 40), img.encodePng(stamp)),
          SignatureMark(1, const PageBox(300, 500, 90, 30), signature),
        ],
      ),
    );
    final found = await text(result);
    expect(found, contains('Approved today'));
    expect(found, contains('مرحبا بالعالم'));
    expect(found, contains('Welcome to Cave Paper'));
    expect(await ink(result, const PageBox(305, 405, 70, 30)), 1);
    expect(
      await ink(result, const PageBox(300, 500, 90, 30)),
      inInclusiveRange(0.1, 0.8),
    );
    expect(await ink(sample, const PageBox(300, 500, 90, 30)), 0);
  }, skip: skip);

  test('an existing line is changed in place', () async {
    final pdf = await open(sample);
    final page = pdf.pages.first;
    final lines = groupLines([
      for (final f in (await page.loadStructuredText()).fragments)
        if (f.text.trim().isNotEmpty)
          (box: DocumentTools.shownBox(f.bounds, page), text: f.text),
    ]);
    await pdf.dispose();
    final line = lines.firstWhere((l) => l.text.startsWith('Welcome'));
    expect(line.text.trim(), 'Welcome to Cave Paper');
    for (final next in ['Welcome home', 'أهلاً وسهلاً', '']) {
      final change = TextReplacement(
        1,
        line.box,
        original: line.text.trim(),
        text: next,
      );
      expect(await tools.canReplaceText(sample, change), isTrue);
      final result = await tools.applyChanges(
        sample,
        PageChanges(marks: [change]),
      );
      final found = await text(result);
      expect(found, isNot(contains('Welcome to Cave Paper')));
      expect(found, contains(next));
      expect(found, contains('Your files. Your device.'));
    }
    expect(
      await tools.canReplaceText(
        sample,
        const TextReplacement(
          1,
          PageBox(300, 600, 50, 10),
          original: 'x',
          text: 'y',
        ),
      ),
      isFalse,
    );
  }, skip: skip);

  test('blacked-out text is gone from the file, not only covered', () async {
    // The banner text at the top of page 1.
    const area = PageBox(50, 62, 260, 26);
    expect(await text(sample), contains('OFFLINE READER'));
    final result = await tools.applyChanges(
      sample,
      const PageChanges(marks: [BlackoutMark(1, area)]),
    );
    expect(await text(result), isNot(contains('OFFLINE')));
    expect(await text(result), contains('Welcome to Cave Paper'));
    expect(await ink(result, area), 1);
    // A rewrite, so the old page is not left behind in the same file.
    expect('%%EOF'.allMatches(String.fromCharCodes(result)), hasLength(1));
  }, skip: skip);

  test('text added in the same edit can be blacked out too', () async {
    final result = await tools.applyChanges(
      sample,
      const PageChanges(
        marks: [
          TextMark(1, PageBox(60, 400, 90, 28), text: 'Secret 42', size: 16),
          BlackoutMark(1, PageBox(50, 395, 140, 40)),
        ],
      ),
    );
    expect(await text(result), isNot(contains('Secret')));
  }, skip: skip);

  test('forms, numbers, watermark and compression render', () async {
    final form = await formPdf();
    final filled = await tools.applyChanges(
      form,
      const PageChanges(fields: {'name': FormValue.text('محمد علي')}),
    );
    final name = (await tools.formFields(form)).first.places.single.box;
    expect(await ink(form, name), 0);
    expect(await ink(filled, name), greaterThan(0.005));

    final numbered = await tools.addPageNumbers(
      sample,
      const PageNumberOptions(startAt: 71, place: PageNumberPlace.topRight),
    );
    expect(await text(numbered, 2), contains('72'));
    final marked = await tools.addWatermark(
      sample,
      const WatermarkOptions(text: 'مسودة'),
    );
    expect(await text(marked, 3), contains('مسودة'));
    final smaller = await tools.compress(sample, CompressionLevel.lossless);
    expect(smaller.length, lessThanOrEqualTo(sample.length));
    expect(await text(smaller), await text(sample));
  }, skip: skip);

  test('a password copy opens only with its password', () async {
    final locked = await tools.addPassword(sample, 'open سر 1');
    final pdf = await open(locked, 'open سر 1');
    expect(pdf.pages, hasLength(3));
    expect(pdf.isEncrypted, isTrue);
    expect(
      (await pdf.pages.first.loadText())!.fullText,
      contains('Welcome to Cave Paper'),
    );
    await pdf.dispose();
    await expectLater(
      PdfDocument.openData(locked, passwordProvider: () async => null),
      throwsA(isA<PdfPasswordException>()),
    );
    final saved = await tools.saveToLibrary(
      locked,
      title: 'Locked',
      pageCount: 3,
      password: 'open سر 1',
    );
    expect(saved.title, 'Locked.pdf');
    expect((await repository.load()).documents.single.pageCount, 3);
  }, skip: skip);

  test(
    'pages become pictures, and scans become searchable',
    () async {
      final pages = await tools
          .toPictures(sample, [1], dpi: 150, format: PictureFormat.jpeg)
          .toList();
      final picture = img.decodeJpg(pages.single)!;
      expect(picture.width, closeTo(595 * 150 / 72, 2));
      final png = await tools
          .toPictures(sample, [2], dpi: 72, format: PictureFormat.png)
          .single;
      expect(img.decodePng(png)!.height, closeTo(842, 2));

      final scan = await tools.fromPictures(pages, paper: PicturePaper.a4);
      expect((await text(scan)).trim(), isEmpty);
      final progress = <double>[];
      final read = await tools.makeSearchable(
        scan,
        onProgress: progress.add,
        startReader: () => TextReader.startWith([
          for (final name in TextReader.languages)
            File('assets/ocr/$name.traineddata').readAsBytesSync(),
        ]),
      );
      expect(read!.pages, 1);
      expect(progress.last, closeTo(1, 0.2));
      final found = await text(read.bytes);
      expect(found, contains('Welcome to Cave Paper'));
      expect(found, contains('Search for the word privacy'));
      // The words sit over their picture and add nothing visible.
      expect(
        await ink(read.bytes, const PageBox(44, 130, 280, 34)),
        closeTo(await ink(scan, const PageBox(44, 130, 280, 34)), 0.001),
      );
      // Nothing to do for a PDF that already has text.
      expect(await tools.makeSearchable(sample), isNull);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('stopping text recognition makes nothing', () async {
    final scan = await tools.fromPictures([
      photoOfPaper(),
    ], paper: PicturePaper.fit);
    await expectLater(
      tools.makeSearchable(scan, isCancelled: () => true),
      throwsA(isA<CancelledException>()),
    );
  }, skip: skip);
}
