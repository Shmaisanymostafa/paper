import 'dart:io';

import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/data/offline_policy.dart';
import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/services/annotated_copy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';

void main() {
  final skip = Platform.environment['PDFIUM_PATH'] == null
      ? 'Set PDFIUM_PATH to the native library for this headless test.'
      : false;
  late Directory dir;
  late LibraryRepository repo;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('paper-annotated-');
    await pdfrxInitialize(tmpPath: dir.path);
    repo = LibraryRepository(Directory('${dir.path}/library'));
  });
  tearDown(() => dir.delete(recursive: true));

  Future<PaperDocument> add(String path) =>
      repo.importPdf(name: path.split('/').last, bytes: File(path).openRead());

  /// Bounds of pixels that differ, as PDF-space fractions of the page.
  Future<HighlightBox?> changedArea(PdfPage before, PdfPage after) async {
    final width = before.width.round(), height = before.height.round();
    final a = (await before.render(
      fullWidth: width * 1.0,
      fullHeight: height * 1.0,
    ))!;
    final b = (await after.render(
      fullWidth: width * 1.0,
      fullHeight: height * 1.0,
    ))!;
    try {
      var left = width, right = -1, top = height, bottom = -1;
      for (var y = 0; y < a.height; y++) {
        for (var x = 0; x < a.width; x++) {
          final i = (y * a.width + x) * 4;
          if (a.pixels[i] == b.pixels[i] &&
              a.pixels[i + 1] == b.pixels[i + 1] &&
              a.pixels[i + 2] == b.pixels[i + 2]) {
            continue;
          }
          if (x < left) left = x;
          if (x > right) right = x;
          if (y < top) top = y;
          if (y > bottom) bottom = y;
        }
      }
      if (right < 0) return null;
      return HighlightBox(
        left.toDouble(),
        (height - top).toDouble(),
        right + 1.0,
        height - bottom - 1.0,
      );
    } finally {
      a.dispose();
      b.dispose();
    }
  }

  for (final path in ['assets/sample.pdf', 'test/fixtures/cropped.pdf']) {
    test(
      'highlight lands where it was made in $path',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final imported = await add(path);
        final source = await PdfDocument.openFile(path);
        final text = await source.pages.first.loadStructuredText();
        final word = text.fragments.first.bounds;
        await repo.updateDocument(
          imported.id,
          (d) => d.copyWith(
            notes: [
              PaperNote(
                id: 'highlight-1',
                page: 1,
                text: 'تعليق على النص',
                createdAt: DateTime.utc(2026, 3, 2),
                boxes: [
                  HighlightBox(word.left, word.top, word.right, word.bottom),
                ],
              ),
            ],
          ),
        );
        final document = (await repo.load()).find(imported.id)!;
        final bytes = await AnnotatedCopy().create(
          repository: repo,
          document: document,
        );
        final copy = await PdfDocument.openData(bytes);
        try {
          final area = (await changedArea(
            source.pages.first,
            copy.pages.first,
          ))!;
          expect(area.left, closeTo(word.left, 2));
          expect(area.right, closeTo(word.right, 2));
          expect(area.top, closeTo(word.top, 2));
          expect(area.bottom, closeTo(word.bottom, 2));
          expect(
            (await copy.pages.first.loadStructuredText()).fullText,
            text.fullText,
          );
        } finally {
          await copy.dispose();
          await source.dispose();
        }
        final out = Platform.environment['ANNOTATED_OUT'];
        if (out != null) {
          await File('$out/${imported.id}.pdf').writeAsBytes(bytes);
        }
        await repo.verifyDocument(document);
      }, OfflineHttpOverrides()),
      skip: skip,
    );
  }

  test('page notes are added and protected files refused', () async {
    PaperNote note(String id, int page) => PaperNote(
      id: id,
      page: page,
      text: 'Note $id',
      createdAt: DateTime.utc(2026),
    );
    final sample = await add('assets/sample.pdf');
    await expectLater(
      AnnotatedCopy().create(repository: repo, document: sample),
      throwsA(isA<LibraryFormatException>()),
    );
    final noted = sample.copyWith(
      notes: [for (var i = 0; i < 80; i++) note('n$i', 2)],
    );
    final bytes = await AnnotatedCopy().create(
      repository: repo,
      document: noted,
    );
    final copy = await PdfDocument.openData(bytes);
    expect(copy.pages.length, 3);
    await copy.dispose();
    await expectLater(
      AnnotatedCopy().create(
        repository: repo,
        document: sample.copyWith(notes: [note('missing', 4)]),
      ),
      throwsA(isA<LibraryFormatException>()),
    );
    for (final name in ['assembly-restricted', 'password-protected']) {
      final protected = await add('test/fixtures/$name.pdf');
      await expectLater(
        AnnotatedCopy().create(
          repository: repo,
          document: protected.copyWith(notes: [note('a', 1)]),
        ),
        throwsException,
      );
    }
  }, skip: skip);
}
