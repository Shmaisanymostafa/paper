// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:io';
import 'dart:ui' as ui;

import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/data/offline_policy.dart';
import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/main.dart';
import 'package:cave_paper/services/document_tools.dart';
import 'package:cave_paper/services/pdf_editing.dart' show readForm;
import 'package:cave_paper/services/picture_picker.dart';
import 'package:cave_paper/ui/scan_screen.dart';
import 'package:cave_paper/ui/strings.dart';
import 'package:cave_paper/ui/theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../test/editing_fixtures.dart';

/// Set to a folder to keep pictures of each screen.
const _captures = String.fromEnvironment('PAPER_CAPTURE_DIR');

class _FakePictures extends PicturePicker {
  const _FakePictures();
  @override
  bool get hasCamera => true;
  @override
  bool get hasGallery => false;
  @override
  Future<Uint8List?> takePhoto() async => photoOfPaper();
  @override
  Future<List<Uint8List?>> chooseFiles({bool multiple = true}) async {
    final page = await _pagePicture();
    return [page, null];
  }
}

Future<Uint8List> _pagePicture() async {
  final data = await rootBundle.load('assets/sample.pdf');
  final tools = DocumentTools(LibraryRepository(Directory.systemTemp));
  return tools
      .toPictures(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        [1],
        dpi: 150,
        format: PictureFormat.jpeg,
      )
      .single;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final boundary = GlobalKey();
  Future<void> capture(WidgetTester tester, String name) async {
    if (_captures.isEmpty) return;
    await tester.pump(const Duration(milliseconds: 300));
    final box =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await box.toImage();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$_captures/$name.png').writeAsBytes(png!.buffer.asUint8List());
    image.dispose();
  }

  Future<void> until(
    WidgetTester tester,
    bool Function() ready, {
    int seconds = 30,
  }) async {
    for (var i = 0; i < seconds * 10 && !ready(); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    if (!ready()) await capture(tester, 'timed-out');
    expect(ready(), isTrue);
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await until(tester, () => finder.evaluate().isNotEmpty);
    await tester.ensureVisible(finder.first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(finder.first);
    await tester.pump(const Duration(milliseconds: 500));
  }

  Finder byKey(String key) => find.byKey(ValueKey(key));

  Future<String> textOf(
    LibraryRepository repo,
    PaperDocument doc,
    int page,
  ) async {
    final pdf = await PdfDocument.openFile(repo.documentFile(doc.id).path);
    try {
      return (await pdf.pages[page - 1].loadStructuredText()).fullText;
    } finally {
      await pdf.dispose();
    }
  }

  for (final (language, size) in const [
    ('en', Size(1100, 800)),
    ('ar', Size(390, 780)),
  ]) {
    testWidgets(
      'sign, write, change, black out and fill in a PDF ($language)',
      (tester) => HttpOverrides.runWithHttpOverrides(() async {
        final s = PaperStrings(language);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final folder = await Directory.systemTemp.createTemp('paper-edit-');
        try {
          final repo = LibraryRepository(folder);
          await repo.setSettings(PaperSettings(language: language));
          final data = await rootBundle.load('assets/sample.pdf');
          final source = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
          final original = await repo.importPdf(
            name: 'sample.pdf',
            bytes: Stream.value(source),
          );
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: PaperApp(repository: repo),
            ),
          );
          final menu = find.byType(PopupMenuButton<String>);
          await until(tester, () => menu.evaluate().isNotEmpty);
          await capture(tester, '$language-library');
          await tap(tester, menu);
          await capture(tester, '$language-menu');
          await tap(tester, find.text(s['markEditor']));
          await until(tester, () => byKey('mark-page').evaluate().isNotEmpty);

          // Draw a signature and use it.
          await tap(tester, byKey('mark-tool-sign'));
          await tap(tester, byKey('signature-draw'));
          final pad = tester.getRect(byKey('signature-pad'));
          final pen = await tester.startGesture(
            pad.centerLeft + const Offset(40, 20),
          );
          for (final step in const [
            Offset(30, -50),
            Offset(30, 60),
            Offset(30, -50),
            Offset(40, 40),
            Offset(40, -20),
          ]) {
            await pen.moveBy(step);
            await tester.pump(const Duration(milliseconds: 20));
          }
          await pen.up();
          await tester.pump();
          await capture(tester, '$language-pad');
          await tap(tester, byKey('signature-use'));
          await until(tester, () => byKey('mark-0').evaluate().isNotEmpty);
          final before = tester.getTopLeft(byKey('mark-0'));
          await tester.drag(byKey('mark-0'), const Offset(30, 60));
          await tester.pump();
          expect(tester.getTopLeft(byKey('mark-0')).dy, greaterThan(before.dy));

          // Write text, bigger than it started.
          await tap(tester, byKey('mark-tool-text'));
          await tester.enterText(
            byKey('mark-text-field'),
            'Approved 2026\nموافق عليه',
          );
          await tester.pump();
          await capture(tester, '$language-text');
          await tap(tester, byKey('mark-text-done'));
          await tap(tester, find.byTooltip(s['markSelectedBigger']));
          await capture(tester, '$language-marks');

          // Change the title of the page.
          await tap(tester, byKey('mark-tool-change'));
          final title = find.bySemanticsLabel(
            RegExp(r'^\s*Welcome to Cave Paper\s*$'),
          );
          await until(tester, () => title.evaluate().isNotEmpty);
          await capture(tester, '$language-change');
          await tap(tester, title);
          await tester.enterText(byKey('ask-text'), 'Signed copy');
          await tap(tester, byKey('ask-text-done'));
          await until(
            tester,
            () => find.text('Signed copy').evaluate().isNotEmpty,
          );

          // Black out the banner.
          await tap(tester, byKey('mark-tool-blackout'));
          final page = tester.getRect(byKey('mark-page'));
          final scale = page.width / 595;
          await tester.dragFrom(
            page.topLeft + const Offset(48, 60) * scale,
            const Offset(270, 32) * scale,
          );
          await tester.pump();
          await capture(tester, '$language-blackout');
          await tap(tester, byKey('mark-tool-blackout'));

          // Fill in the form on the last page.
          for (var i = 0; i < 2; i++) {
            await tap(tester, find.byTooltip(s['nextPage']));
          }
          await capture(tester, '$language-page3');
          await tap(tester, byKey('field-demo_name-0'));
          await tester.enterText(byKey('ask-text'), 'محمد');
          await tap(tester, byKey('ask-text-done'));
          await tap(tester, byKey('field-demo_consent-0'));
          await capture(tester, '$language-form');

          await tap(tester, byKey('mark-save'));
          await until(tester, () => byKey('new-title').evaluate().isNotEmpty);
          await capture(tester, '$language-save');
          await tester.enterText(byKey('new-title'), 'Signed');
          await tap(tester, byKey('new-title-save'));
          await until(
            tester,
            () => find.text(s['editSaved']).evaluate().isNotEmpty,
          );
          await capture(tester, '$language-saved');

          final library = await repo.load();
          final saved = library.documents.singleWhere(
            (d) => d.title == 'Signed.pdf',
          );
          final first = await textOf(repo, saved, 1);
          expect(first, contains('Approved 2026'));
          expect(first, contains('Signed copy'));
          expect(first, isNot(contains('Welcome to Cave Paper')));
          expect(first, isNot(contains('OFFLINE READER')));
          final fields = {
            for (final f in readForm(
              await repo.documentFile(saved.id).readAsBytes(),
            ))
              f.name: f,
          };
          expect(fields['demo_name']!.value, 'محمد');
          expect(fields['demo_consent']!.checked, isFalse);
          // The original is untouched.
          await repo.verifyDocument(original);
          expect(await repo.documentFile(original.id).readAsBytes(), source);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 1));
          await folder.delete(recursive: true);
        }
      }, OfflineHttpOverrides()),
    );

    testWidgets(
      'PDF tools and scanning make new documents ($language)',
      (tester) => HttpOverrides.runWithHttpOverrides(() async {
        final s = PaperStrings(language);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final folder = await Directory.systemTemp.createTemp('paper-tools-');
        try {
          final repo = LibraryRepository(folder);
          await repo.setSettings(PaperSettings(language: language));
          final data = await rootBundle.load('assets/sample.pdf');
          await repo.importPdf(
            name: 'sample.pdf',
            bytes: Stream.value(
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            ),
          );
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: PaperApp(repository: repo),
            ),
          );

          Future<void> tool(String name) async {
            final row = find.ancestor(
              of: find.text('sample.pdf'),
              matching: find.byType(ListTile),
            );
            final menu = find.descendant(
              of: row,
              matching: find.byType(PopupMenuButton<String>),
            );
            await tap(tester, menu);
            await tap(tester, find.text(s['pdfTools']));
            await until(
              tester,
              () => byKey('tool-$name').evaluate().isNotEmpty,
            );
            if (name == 'numbers') await capture(tester, '$language-tools');
            await tap(tester, byKey('tool-$name'));
          }

          Future<void> saved(int count) async {
            var documents = 0;
            for (var i = 0; i < 300 && documents < count; i++) {
              await tester.pump(const Duration(milliseconds: 100));
              documents = (await repo.load()).documents.length;
            }
            if (documents != count) {
              await capture(tester, '$language-not-saved');
            }
            expect(documents, count);
            await tester.pump(const Duration(seconds: 1));
          }

          await tool('numbers');
          await until(tester, () => byKey('tool-make').evaluate().isNotEmpty);
          await capture(tester, '$language-numbers');
          await tap(tester, byKey('tool-make'));
          await saved(2);

          await tool('watermark');
          await until(tester, () => byKey('tool-make').evaluate().isNotEmpty);
          await capture(tester, '$language-watermark');
          await tap(tester, byKey('tool-make'));
          await saved(3);

          await tool('password');
          await until(tester, () => byKey('tool-make').evaluate().isNotEmpty);
          await tester.enterText(byKey('password-new'), 'secret 1');
          await tester.enterText(byKey('password-again'), 'secret 2');
          await tap(tester, byKey('tool-make'));
          expect(find.text(s['passwordDifferent']), findsOneWidget);
          await capture(tester, '$language-password');
          await tap(tester, byKey('password-again'));
          await tester.enterText(byKey('password-again'), 'secret 1');
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.text(s['passwordDifferent']), findsNothing);
          await tap(tester, byKey('tool-make'));
          await saved(4);

          await tool('compress');
          await until(
            tester,
            () => byKey('compress-lossless').evaluate().isNotEmpty,
          );
          await capture(tester, '$language-compress');
          await tap(tester, byKey('compress-lossless'));
          await saved(5);

          await tester.pumpWidget(const SizedBox());
          PaperDocument? scanned;
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                locale: Locale(language),
                supportedLocales: const [Locale('en'), Locale('ar')],
                localizationsDelegates: GlobalMaterialLocalizations.delegates,
                theme: PaperTheme.build(Appearance.light, language: language),
                home: Builder(
                  builder: (context) => Center(
                    child: FilledButton(
                      onPressed: () async =>
                          scanned = await Navigator.push<PaperDocument>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => ScanScreen(
                                repository: repo,
                                strings: s,
                                pictures: const _FakePictures(),
                              ),
                            ),
                          ),
                      child: const Text('go'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tap(tester, find.text('go'));
          await capture(tester, '$language-scan-empty');
          await tap(tester, byKey('scan-camera'));
          await until(tester, () => byKey('scan-page-0').evaluate().isNotEmpty);
          await tap(tester, byKey('scan-files'));
          await until(tester, () => byKey('scan-page-1').evaluate().isNotEmpty);
          // The second file was too large, and the person is told.
          await until(
            tester,
            () => find
                .text(s['scanPictureErrors'].replaceAll('{count}', '1'))
                .evaluate()
                .isNotEmpty,
          );
          await capture(tester, '$language-scan');
          await tap(tester, byKey('scan-adjust-0'));
          await until(
            tester,
            () => byKey('scan-corner-0').evaluate().isNotEmpty,
          );
          await tester.drag(byKey('scan-corner-0'), const Offset(12, 14));
          await tap(tester, byKey('scan-style-blackAndWhite'));
          await capture(tester, '$language-adjust');
          await tap(tester, byKey('scan-adjust-done'));
          await until(
            tester,
            () => find.text(s['scanBlackWhite']).evaluate().isNotEmpty,
          );
          final save = byKey('scan-save');
          await until(
            tester,
            () => tester.widget<FilledButton>(save).onPressed != null,
          );
          await tap(tester, save);
          await tap(tester, byKey('new-title-save'));
          await capture(tester, '$language-progress');
          await until(tester, () => scanned != null, seconds: 90);
          expect(scanned!.pageCount, 2);
          expect(
            await textOf(repo, scanned!, 2),
            contains('Welcome to Cave Paper'),
          );
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 1));
          await folder.delete(recursive: true);
        }
      }, OfflineHttpOverrides()),
    );
  }
}
