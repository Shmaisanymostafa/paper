import 'dart:io';

import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/data/offline_policy.dart';
import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/ui/reader_screen.dart';
import 'package:cave_paper/ui/reader_scroll_handle.dart';
import 'package:cave_paper/ui/strings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';

const _pages = 60;

Future<List<int>> _longPdf() {
  final pdf = pw.Document();
  for (var page = 1; page <= _pages; page++) {
    pdf.addPage(
      pw.Page(
        build: (_) => pw.Column(
          children: [
            pw.SizedBox(height: 150),
            pw.UrlLink(
              destination: 'https://example.com/$page',
              child: pw.Container(width: 300, height: 60),
            ),
            pw.SizedBox(height: 150),
            pw.Text('Page $page'),
          ],
        ),
      ),
    );
  }
  return pdf.save();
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
    final dir = await Directory.systemTemp.createTemp('paper-scroll-native-');
    debugDefaultTargetPlatformOverride = platform;
    try {
      await pdfrxFlutterInitialize();
      final repo = LibraryRepository(dir);
      final document = await repo.importPdf(
        name: 'long.pdf',
        bytes: Stream.value(await _longPdf()),
      );
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(language),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          // The test window is wider than the surface; the status bar is ours.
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
  // Slid away, the bars are still built but take no touches.
  bool barsShow(WidgetTester tester) =>
      tester.getTopLeft(find.byType(AppBar)).dy >= 0;
  Future<void> tapPage(WidgetTester tester, Offset at) async {
    await tester.tapAt(at);
    // The viewer waits to see whether this is a double tap.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
  }

  // Without frames in between: a slow test frame just before the finger lifts
  // would look like a finger that stopped.
  Future<void> swipe(WidgetTester tester, double speed) => tester.fling(
    viewer,
    const Offset(0, -300),
    speed,
    frameInterval: const Duration(seconds: 1),
  );

  double pageTop(PdfViewerController view, int page) =>
      (view.layout.pageLayouts[page - 1].top - view.visibleRect.top) *
      view.currentZoom;

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'a fast swipe passes many pages on $platform',
      (tester) => run(tester, platform, (repo, view) async {
        await swipe(tester, 8000);
        await tester.pumpAndSettle();
        expect(view.pageNumber, greaterThan(6));
        expect(barsShow(tester), isFalse);
        // A slow drag still moves only as far as the finger.
        final before = view.visibleRect.top * view.currentZoom;
        await tester.timedDrag(
          viewer,
          const Offset(0, -200),
          const Duration(seconds: 1),
        );
        await tester.pumpAndSettle();
        final moved = view.visibleRect.top * view.currentZoom - before;
        expect(moved, inInclusiveRange(120, 500));
      }),
    );
  }

  testWidgets(
    'bars hide on scrolling, toggle on a tap and never move the page',
    (tester) => run(tester, TargetPlatform.android, (repo, view) async {
      const blank = Offset(60, 600);
      expect(barsShow(tester), isTrue);
      // The first page starts below the top bar, not behind it.
      expect(pageTop(view, 1), inInclusiveRange(56, 70));

      var position = view.value.clone();
      await tapPage(tester, blank);
      expect(barsShow(tester), isFalse);
      expect(view.value, position);
      await tapPage(tester, blank);
      expect(barsShow(tester), isTrue);
      expect(view.value, position);

      await tester.drag(viewer, const Offset(0, -150));
      await tester.pumpAndSettle();
      expect(barsShow(tester), isFalse);
      await tester.drag(viewer, const Offset(0, 100));
      await tester.pumpAndSettle();
      expect(barsShow(tester), isFalse);
      await tapPage(tester, blank);
      expect(barsShow(tester), isTrue);

      // A touch stops a gliding page and does not count as a tap.
      await swipe(tester, 6000);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      final finger = await tester.startGesture(blank);
      position = view.value.clone();
      // Only one frame: on a slow machine more would make this a long press,
      // which opens a menu.
      await tester.pump();
      expect(view.value, position);
      await finger.up();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(view.value, position);
      expect(barsShow(tester), isFalse);

      // A page jump lands between the bars.
      await tapPage(tester, blank);
      await tester.tap(find.byTooltip('Next page'));
      await tester.pumpAndSettle();
      final top = pageTop(view, view.pageNumber!);
      expect(top, greaterThanOrEqualTo(56));
      expect(
        24 +
            top +
            view.layout.pageLayouts[view.pageNumber! - 1].height *
                view.currentZoom,
        lessThan(tester.getTopLeft(find.byTooltip('Next page')).dy),
      );

      // The end of the last page can be scrolled clear of the bottom bar.
      await view.goToPage(pageNumber: _pages, duration: Duration.zero);
      await tester.pumpAndSettle();
      await swipe(tester, 8000);
      await tester.pumpAndSettle();
      final end =
          (view.layout.pageLayouts.last.bottom - view.visibleRect.top) *
          view.currentZoom;
      await tapPage(tester, blank);
      expect(
        24 + end,
        lessThan(tester.getTopLeft(find.byTooltip('Next page')).dy),
      );

      // Drawing needs its tools.
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(PaperStrings('en')['draw']));
      await tester.pumpAndSettle();
      await tester.tap(find.text(PaperStrings('en')['draw']));
      await tester.pumpAndSettle();
      await tester.drag(viewer, const Offset(0, -150));
      await tester.pumpAndSettle();
      expect(barsShow(tester), isTrue);
    }),
  );

  for (final language in ['en', 'ar']) {
    testWidgets(
      'the $language handle drags through the whole document',
      (tester) => run(tester, TargetPlatform.android, (repo, view) async {
        await tester.drag(viewer, const Offset(0, -100));
        await tester.pump(const Duration(milliseconds: 300));
        final label = find.descendant(
          of: find.byType(ReaderScrollHandle),
          matching: find.byType(Text),
        );
        expect(tester.widget<Text>(label).data, endsWith(' / $_pages'));
        expect(
          tester.getCenter(label).dx,
          language == 'ar' ? lessThan(120) : greaterThan(290),
        );
        await tester.drag(label, const Offset(0, 900));
        await tester.pump();
        await tester.pump();
        expect(view.pageNumber, _pages);
        expect(tester.widget<Text>(label).data, '$_pages / $_pages');
        await tester.drag(label, const Offset(0, -900));
        await tester.pumpAndSettle();
        expect(view.pageNumber, 1);
        // It leaves the page alone when nothing moves.
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<AnimatedOpacity>(
                find.ancestor(
                  of: label,
                  matching: find.byType(AnimatedOpacity),
                ),
              )
              .opacity,
          0,
        );
      }, language: language),
    );
  }

  testWidgets(
    'links open with or without the optional highlight',
    (tester) => run(tester, TargetPlatform.android, (repo, view) async {
      final s = PaperStrings('en');
      PdfViewerParams params() => tester.widget<PdfViewer>(viewer).params;
      Future<void> openLink() async {
        final page = view.layout.pageLayouts.first;
        // Links load with the page.
        await tester.pump(const Duration(seconds: 1));
        final link = (await view.document.pages.first.loadLinks()).first;
        final center = link.rects.first
            .toRectInDocument(page: view.document.pages.first, pageRect: page)
            .center;
        await tapPage(
          tester,
          tester.getTopLeft(viewer) +
              (center - view.visibleRect.topLeft) * view.currentZoom,
        );
        expect(find.textContaining('example.com/1'), findsOneWidget);
        await tester.tap(find.text(s['close']).last);
        await tester.pumpAndSettle();
        expect(barsShow(tester), isTrue);
      }

      expect(params().linkHandlerParams!.customPainter, isNot(paintRealLinks));
      await openLink();
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(s['pageDisplay']));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s['pageDisplay']));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s['highlightLinks']));
      await tester.pump();
      await tester.tap(find.text(s['save']));
      await tester.pumpAndSettle();
      expect(params().linkHandlerParams!.customPainter, paintRealLinks);
      PaperSettings? saved;
      for (var i = 0; i < 50 && saved?.highlightLinks != true; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        saved = (await repo.load()).settings;
      }
      expect(saved!.highlightLinks, isTrue);
      await openLink();
    }),
  );

  testWidgets(
    'desktop keeps its fixed bars',
    (tester) => run(tester, TargetPlatform.linux, (repo, view) async {
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).appBar, isNotNull);
      await tapPage(tester, const Offset(600, 500));
      await tester.drag(viewer, const Offset(0, -150));
      await tester.pumpAndSettle();
      expect(barsShow(tester), isTrue);
    }, size: const Size(900, 800)),
  );
}
