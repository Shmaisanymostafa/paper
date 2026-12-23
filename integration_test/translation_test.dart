// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:io';
import 'dart:ui' as ui;

import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/data/offline_policy.dart';
import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/services/text_translator.dart';
import 'package:cave_paper/ui/reader_screen.dart';
import 'package:cave_paper/ui/strings.dart';
import 'package:cave_paper/ui/theme.dart';
import 'package:cave_paper/ui/translation_sheet.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';

/// Set to a folder to keep pictures of the result.
const _captures = String.fromEnvironment('PAPER_CAPTURE_DIR');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<Uint8List> pdfWith(String text, {required bool arabic}) async {
    final font = pw.Font.ttf(
      await rootBundle.load(
        'assets/fonts/IBMPlexSans${arabic ? 'Arabic' : ''}-Regular.ttf',
      ),
    );
    final pdf = pw.Document()
      ..addPage(
        pw.Page(
          build: (_) => pw.Text(
            text,
            textDirection: arabic ? pw.TextDirection.rtl : pw.TextDirection.ltr,
            style: pw.TextStyle(font: font, fontSize: 34),
          ),
        ),
      );
    return pdf.save();
  }

  for (final (language, text, expected) in [
    (
      'en',
      'Solar cells are used to turn sunlight into electricity.',
      RegExp('الشمس.*(كهرباء|الكهرباء)'),
    ),
    (
      'ar',
      'ذهبت إلى السوق أمس واشتريت خبزا وزيتونا.',
      RegExp('market.*(bread|olives)'),
    ),
  ]) {
    testWidgets('selected $language text is translated offline', (
      tester,
    ) async {
      final boundary = GlobalKey();
      await HttpOverrides.runWithHttpOverrides(() async {
        final dir = await Directory.systemTemp.createTemp('paper-translate-');
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          expect(TextTranslator().isAvailable, isTrue);
          final models = Directory(
            '${(await getApplicationCacheDirectory()).path}/translation-models',
          );
          if (await models.exists()) await models.delete(recursive: true);
          await pdfrxFlutterInitialize();
          final s = PaperStrings(language);
          final repo = LibraryRepository(dir);
          final document = await repo.importPdf(
            name: 'text.pdf',
            bytes: Stream.value(await pdfWith(text, arabic: language == 'ar')),
          );
          await tester.binding.setSurfaceSize(const Size(412, 870));
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                theme: PaperTheme.build(Appearance.light, language: language),
                debugShowCheckedModeBanner: false,
                locale: Locale(language),
                supportedLocales: const [Locale('en'), Locale('ar')],
                localizationsDelegates: GlobalMaterialLocalizations.delegates,
                // The test window is wider than the surface.
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(size: const Size(412, 870)),
                  child: child!,
                ),
                home: ReaderScreen(
                  repository: repo,
                  document: document,
                  strings: s,
                ),
              ),
            ),
          );
          Future<void> capture(String name) async {
            if (_captures.isEmpty) return;
            final box =
                boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await box.toImage(pixelRatio: 2);
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            await File('$_captures/translate-$language-$name.png')
                .writeAsBytes(png!.buffer.asUint8List());
            image.dispose();
          }

          Future<void> until(bool Function() ready, {int seconds = 30}) async {
            for (var i = 0; i < seconds * 10 && !ready(); i++) {
              await tester.pump(const Duration(milliseconds: 100));
            }
            if (!ready()) await capture('timed-out');
            expect(ready(), isTrue);
            await tester.pumpAndSettle();
          }

          final menu = find.byType(PopupMenuButton<String>);
          await until(
            () =>
                tester.any(menu) &&
                tester.widget<PopupMenuButton<String>>(menu).enabled,
          );
          final view = tester
              .widget<PdfViewer>(find.byType(PdfViewer))
              .controller!;
          final page = await view.document.pages.first.loadStructuredText();
          final word = page.fragments.first.bounds;
          final onPage = view.layout.pageLayouts.first;
          await tester.longPressAt(
            view.documentToGlobal(
              onPage.topLeft +
                  Offset(
                    word.center.x,
                    view.document.pages.first.height - word.center.y,
                  ),
            )!,
          );
          await until(() => tester.any(find.text(s['selectionTranslate'])));
          await capture('menu');
          // Take the whole text, then translate it.
          final all = find.text(
            MaterialLocalizations.of(tester.element(find.byType(PdfViewer)))
                .selectAllButtonLabel,
          );
          await tester.tap(all);
          await until(() => tester.any(find.text(s['selectionTranslate'])));
          await tester.tap(find.text(s['selectionTranslate']));
          await until(() => tester.any(find.byType(TranslationSheet)));
          await until(
            () => !tester.any(find.text(s['translateWorking'])),
            seconds: 150,
          );
          expect(find.text(s['translateFailed']), findsNothing);
          final shown = tester
              .widgetList<SelectableText>(
                find.descendant(
                  of: find.byType(TranslationSheet),
                  matching: find.byType(SelectableText),
                ),
              )
              .first
              .data!;
          debugPrint('TRANSLATED: $shown');
          await capture('result');
          expect(shown, matches(expected));
          Navigator.pop(tester.element(find.byType(TranslationSheet)));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          // Frees the memory; the unpacked files stay for next time.
          await TextTranslator().release();
          expect(models.listSync(), hasLength(3));
        } finally {
          debugDefaultTargetPlatformOverride = null;
          await tester.binding.setSurfaceSize(null);
          await dir.delete(recursive: true);
        }
      }, OfflineHttpOverrides());
    }, timeout: const Timeout(Duration(minutes: 6)));
  }
}
