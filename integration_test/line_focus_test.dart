// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:io';

import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/data/offline_policy.dart';
import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/services/document_tools.dart';
import 'package:cave_paper/ui/line_focus_layer.dart';
import 'package:cave_paper/ui/reader_screen.dart';
import 'package:cave_paper/ui/strings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';

const _english =
    'Reading one line at a time helps the eye stay in place on a dense page '
    'and keeps the lines around it from pulling attention away again.';
const _arabic =
    'قراءة سطر واحد في كل مرة تساعد العين على البقاء في مكانها داخل الصفحة '
    'المزدحمة وتمنع الأسطر المجاورة من تشتيت الانتباه مرة أخرى.';

/// Text, columns, a blank page, a scan of the first page and a photo.
Future<Uint8List> _book(bool arabic) async {
  final font = pw.Font.ttf(
    await rootBundle.load(
      'assets/fonts/${arabic ? 'IBMPlexSansArabic' : 'IBMPlexSans'}'
      '-Regular.ttf',
    ),
  );
  final style = pw.TextStyle(font: font, fontSize: 13, lineSpacing: 5);
  final text = List.filled(9, arabic ? _arabic : _english).join(' ');
  final short = List.filled(5, arabic ? _arabic : _english).join(' ');
  pw.Page page(pw.Widget Function() build) => pw.Page(
    pageFormat: pdf.PdfPageFormat.a4,
    textDirection: arabic ? pw.TextDirection.rtl : pw.TextDirection.ltr,
    build: (_) => build(),
  );
  final first = pw.Document()..addPage(page(() => pw.Text(text, style: style)));
  final opened = await PdfDocument.openData(await first.save());
  final gray = await DocumentTools.grayPage(opened.pages.first, 150);
  await opened.dispose();
  final scan = img.encodeJpg(
    img.Image.fromBytes(
      width: gray.width,
      height: gray.height,
      bytes: gray.pixels.buffer,
      numChannels: 1,
    ).convert(numChannels: 3),
  );
  final photo = img.Image(width: 300, height: 420);
  for (final p in photo) {
    p.setRgb(p.x * 255 ~/ 300, 120, p.y * 255 ~/ 420);
  }
  pw.Page picture(Uint8List bytes) => pw.Page(
    pageFormat: pdf.PdfPageFormat.a4,
    margin: pw.EdgeInsets.zero,
    build: (_) => pw.Image(pw.MemoryImage(bytes), fit: pw.BoxFit.fill),
  );
  final book = pw.Document()
    ..addPage(page(() => pw.Text(text, style: style)))
    ..addPage(
      page(
        () => pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Expanded(child: pw.Text(short, style: style)),
            pw.SizedBox(width: 24),
            pw.Expanded(child: pw.Text(short, style: style)),
          ],
        ),
      ),
    )
    ..addPage(page(pw.SizedBox.new))
    ..addPage(picture(scan))
    ..addPage(picture(img.encodeJpg(photo)));
  return book.save();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> run(
    WidgetTester tester,
    TargetPlatform platform,
    Future<void> Function(LibraryRepository repo, PdfViewerController view)
    body, {
    String language = 'en',
    Size size = const Size(412, 870),
  }) => HttpOverrides.runWithHttpOverrides(() async {
    final dir = await Directory.systemTemp.createTemp('paper-lines-native-');
    debugDefaultTargetPlatformOverride = platform;
    try {
      await pdfrxFlutterInitialize();
      final repo = LibraryRepository(dir);
      final document = await repo.importPdf(
        name: 'book.pdf',
        bytes: Stream.value(await _book(language == 'ar')),
      );
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(language),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              size: size,
              padding: const EdgeInsets.only(top: 24),
              viewPadding: const EdgeInsets.only(top: 24),
            ),
            child: child!,
          ),
          home: ReaderScreen(
            repository: repo,
            document: document,
            strings: PaperStrings(language),
          ),
        ),
      );
      final menu = find.byType(PopupMenuButton<String>);
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (tester.any(menu) &&
            tester.widget<PopupMenuButton<String>>(menu).enabled) {
          break;
        }
      }
      await tester.pumpAndSettle();
      await body(
        repo,
        tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    } finally {
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
      await dir.delete(recursive: true);
    }
  }, OfflineHttpOverrides());

  final viewer = find.byType(PdfViewer);
  final layer = find.byType(LineFocusLayer);

  bool barsShow(WidgetTester tester) =>
      tester.getTopLeft(find.byType(AppBar)).dy >= 0;

  /// The clear band on the screen, below the status bar.
  Rect band(WidgetTester tester) => tester
      .widgetList<CustomPaint>(
        find.descendant(of: layer, matching: find.byType(CustomPaint)),
      )
      .map((w) => w.painter)
      .whereType<LineFocusPainter>()
      .single
      .band()!
      .rect;

  /// The band in document units.
  Rect inDocument(WidgetTester tester, PdfViewerController view) {
    final rect = band(tester), zoom = view.currentZoom;
    return (rect.topLeft / zoom + view.visibleRect.topLeft) &
        (rect.size / zoom);
  }

  // Finding lines on scans takes real time.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
    }
  }

  Future<void> start(WidgetTester tester, PaperStrings s) async {
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(s['lineFocus']));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s['lineFocus']));
    await settle(tester);
    expect(layer, findsOneWidget);
  }

  Future<void> tapAt(WidgetTester tester, double part) async {
    final area = tester.getRect(viewer);
    await tester.tapAt(Offset(area.center.dx, area.top + area.height * part));
  }

  for (final language in ['en', 'ar']) {
    testWidgets(
      'taps move line by line through the $language book',
      (tester) => run(tester, TargetPlatform.android, language: language, (
        repo,
        view,
      ) async {
        await start(tester, PaperStrings(language));
        expect(barsShow(tester), isFalse);
        final pages = view.layout.pageLayouts;
        final first = inDocument(tester, view);
        expect(
          first.top,
          inInclusiveRange(pages[0].top + 40, pages[0].top + 80),
        );

        await tapAt(tester, 0.8);
        await settle(tester);
        final second = inDocument(tester, view);
        expect(second.top - first.top, inInclusiveRange(14, 32));
        await tapAt(tester, 0.1);
        await settle(tester);
        expect(inDocument(tester, view).top, closeTo(first.top, 0.5));

        // Quick taps all count, also while the page is still moving.
        for (var i = 0; i < 5; i++) {
          await tapAt(tester, 0.8);
          await tester.pump(const Duration(milliseconds: 60));
        }
        await settle(tester);
        final sixth = inDocument(tester, view);
        expect(
          (sixth.top - first.top) / (second.top - first.top),
          closeTo(5, 0.4),
        );

        // On through the columns, past the blank page, to the scan.
        final columns = <double>[];
        var last = sixth;
        for (var i = 0; i < 120; i++) {
          await tapAt(tester, 0.8);
          await tester.pump(const Duration(milliseconds: 50));
          await tester.pumpAndSettle(const Duration(milliseconds: 50));
          // A scan can take a moment, and longer in a debug build.
          for (var t = 0; t < 100 && inDocument(tester, view) == last; t++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          await tester.pumpAndSettle(const Duration(milliseconds: 50));
          final now = inDocument(tester, view);
          expect(now, isNot(last));
          last = now;
          final middle = band(tester).center.dy;
          expect(middle, inInclusiveRange(0, tester.getSize(viewer).height));
          if (pages[1].overlaps(now)) {
            expect(now.width, lessThan(pages[1].width * 0.6));
            if (columns.isEmpty || columns.last != now.left) {
              columns.add(now.left);
            }
          }
          expect(pages[2].overlaps(now), isFalse);
          if (pages[3].overlaps(now)) break;
        }
        expect(columns, hasLength(2));
        expect(columns.first < columns.last, language == 'en');
        // The scan shows the same first line as the text page it was made of.
        expect(pages[3].overlaps(last), isTrue);
        expect(
          last.center.dy - pages[3].top,
          closeTo(first.center.dy - pages[0].top, 5),
        );
        expect(barsShow(tester), isFalse);
      }),
    );
  }

  testWidgets(
    'scrolling picks lines, the middle shows the bars and back leaves',
    (tester) => run(tester, TargetPlatform.android, (repo, view) async {
      final s = PaperStrings('en');
      await start(tester, s);
      final first = inDocument(tester, view);
      await tester.timedDrag(
        viewer,
        const Offset(0, -260),
        const Duration(milliseconds: 600),
      );
      await settle(tester);
      expect(inDocument(tester, view).top, greaterThan(first.top + 100));
      await tester.pump(const Duration(milliseconds: 300));

      final position = view.value.clone();
      await tapAt(tester, 0.45);
      await settle(tester);
      expect(barsShow(tester), isTrue);
      expect(view.value, position);
      await tapAt(tester, 0.45);
      await settle(tester);
      expect(barsShow(tester), isFalse);

      // Settings change the view at once and are remembered.
      final one = band(tester).height;
      await tester.tap(find.byTooltip(s['lineFocusSettings']));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s['lineFocusThreeLines']));
      await tester.pumpAndSettle();
      expect(band(tester).height, greaterThan(one * 2));
      await tester.drag(find.byType(Slider), const Offset(200, 0));
      await tester.pumpAndSettle();
      PaperSettings? saved;
      for (var i = 0; i < 50 && saved?.lineDimness != 0.9; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        saved = (await repo.load()).settings;
      }
      expect(saved!.lineDimness, 0.9);
      expect(saved.focusLineCount, 3);
      expect(saved.darkLineDimness, 0.75);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(layer, findsNothing);
      expect(viewer, findsOneWidget);
      await tapAt(tester, 0.8);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(barsShow(tester), isTrue);
    }),
  );

  testWidgets(
    'the band on a photo is moved by hand',
    (tester) => run(tester, TargetPlatform.android, (repo, view) async {
      final s = PaperStrings('en');
      await start(tester, s);
      await view.goToPage(pageNumber: 5, duration: Duration.zero);
      await settle(tester);
      final handle = find.byKey(const ValueKey('line-focus-band'));
      expect(handle, findsOneWidget);
      expect(find.text(s['lineFocusPlainHint']), findsOneWidget);
      final before = band(tester);
      final position = view.value.clone();
      await tester.drag(handle, const Offset(0, -150));
      await settle(tester);
      expect(view.value, position);
      final moved = band(tester);
      expect(before.top - moved.top, inInclusiveRange(100, 151));
      final at = inDocument(tester, view);
      await tapAt(tester, 0.9);
      await settle(tester);
      expect(
        inDocument(tester, view).top - at.top,
        inInclusiveRange(at.height * 0.4, at.height * 1.6),
      );
    }),
  );

  testWidgets(
    'desktop uses the arrow keys, Escape and search',
    (tester) => run(tester, TargetPlatform.linux, (repo, view) async {
      final s = PaperStrings('en');
      await start(tester, s);
      expect(barsShow(tester), isTrue);
      final first = inDocument(tester, view);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      final second = inDocument(tester, view);
      expect(second.top - first.top, inInclusiveRange(14, 32));
      // The same once the viewer itself has the keyboard.
      await tapAt(tester, 0.45);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      expect(
        inDocument(tester, view).top - second.top,
        closeTo(second.top - first.top, 3),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await settle(tester);
      expect(inDocument(tester, view).top, closeTo(second.top, 0.5));

      // Going to a page starts at its first line, and a blank page is passed.
      final pages = view.layout.pageLayouts;
      await tester.tap(find.byTooltip('Next page'));
      await settle(tester);
      expect(
        inDocument(tester, view).top - pages[1].top,
        inInclusiveRange(40, 80),
      );
      await tester.tap(find.byTooltip('Next page'));
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await settle(tester);
      expect(pages[1].overlaps(inDocument(tester, view)), isTrue);
      await tester.tap(find.byTooltip('Previous page'));
      await settle(tester);
      expect(inDocument(tester, view).top, closeTo(first.top, 0.5));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);

      // Zooming in keeps the line, and the next one is scrolled into view.
      await tester.tap(find.byTooltip(s['zoomIn']));
      await settle(tester);
      expect(inDocument(tester, view).top, closeTo(second.top, 0.5));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      expect(band(tester).center.dy, inInclusiveRange(0, 700));

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(layer, findsNothing);
      expect(viewer, findsOneWidget);
    }, size: const Size(900, 800)),
  );
}
