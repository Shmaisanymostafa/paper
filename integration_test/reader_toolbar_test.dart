import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/data/offline_policy.dart';
import 'package:cave_paper/domain/page_display.dart';
import 'package:cave_paper/ui/reader_screen.dart';
import 'package:cave_paper/ui/strings.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'offline reader toolbar cancel, persistence, responsive RTL and search',
    (tester) => HttpOverrides.runWithHttpOverrides(() async {
      final dir = await Directory.systemTemp.createTemp(
        'paper-toolbar-native-',
      );
      try {
        await pdfrxFlutterInitialize();
        final asset = await rootBundle.load('assets/sample.pdf');
        final bytes = asset.buffer.asUint8List(
          asset.offsetInBytes,
          asset.lengthInBytes,
        );
        final repo = LibraryRepository(dir);
        final document = await repo.importPdf(
          name: 'sample.pdf',
          bytes: Stream.value(bytes),
        );
        Future<void> waitFor(bool Function() ready) async {
          for (var i = 0; i < 100 && !ready(); i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          expect(ready(), isTrue);
        }

        Future<void> open(String language, Size size) async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await tester.binding.setSurfaceSize(size);
          final s = PaperStrings(language);
          await tester.pumpWidget(
            MaterialApp(
              locale: Locale(language),
              supportedLocales: const [Locale('en'), Locale('ar')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              // The layout follows the app window, which can be narrower than
              // the test surface.
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(size: size),
                child: child!,
              ),
              home: ReaderScreen(
                repository: repo,
                document: document,
                strings: s,
              ),
            ),
          );
          await waitFor(() {
            final menu = find.byType(PopupMenuButton<String>);
            return menu.evaluate().isNotEmpty &&
                tester.widget<PopupMenuButton<String>>(menu).enabled;
          });
        }

        Future<void> customize(String language) async {
          final s = PaperStrings(language);
          await tester.tap(find.byType(PopupMenuButton<String>));
          await tester.pumpAndSettle();
          // On a phone the menu is longer than the screen.
          await tester.ensureVisible(find.text(s['toolbarCustomize']));
          await tester.pumpAndSettle();
          await tester.tap(find.text(s['toolbarCustomize']));
          await tester.pumpAndSettle();
        }

        await open('en', const Size(1280, 900));
        await customize('en');
        await tester.tap(
          find.widgetWithText(CheckboxListTile, 'Add a page note'),
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect((await repo.load()).settings.pinnedTools, 0);
        await customize('en');
        await tester.tap(
          find.widgetWithText(CheckboxListTile, 'Add a page note'),
        );
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        final pinnedNote = find.byWidgetPredicate(
          (w) => w is IconButton && w.tooltip == 'Add a page note',
        );
        await waitFor(() => pinnedNote.evaluate().isNotEmpty);
        expect(pinnedNote, findsOneWidget);
        expect((await repo.load()).settings.pinnedTools, 1);
        await tester.tap(
          find.byWidgetPredicate(
            (w) =>
                w is IconButton &&
                (w.tooltip?.startsWith('Search this PDF') ?? false),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).first, 'Cave Paper');
        await waitFor(() => find.byType(ListTile).evaluate().isNotEmpty);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byType(PopupMenuButton<String>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Page display…'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Two pages, left to right'));
        await tester.tap(find.text('Dark pages'));
        await tester.pump();
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        await waitFor(
          () =>
              tester
                  .widget<PdfViewer>(find.byType(PdfViewer))
                  .params
                  .darkMode !=
              null,
        );
        final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer));
        expect(viewer.params.layoutStrategy, const FacingPagesLayout());
        expect(viewer.params.darkMode, isNotNull);
        await tester.tap(
          find.byWidgetPredicate(
            (w) => w is IconButton && w.tooltip == 'Next page',
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        final controller = viewer.controller!;
        for (final page in [2, 3]) {
          expect(
            controller.visibleRect.inflate(1).left,
            lessThanOrEqualTo(controller.layout.pageLayouts[page - 1].left),
          );
          expect(
            controller.visibleRect.inflate(1).right,
            greaterThanOrEqualTo(controller.layout.pageLayouts[page - 1].right),
          );
        }
        final display = (await repo.load()).settings;
        expect(display.pageSpread, PageSpread.facing);
        expect(display.darkPages, isTrue);
        expect(tester.takeException(), isNull);
        Future<void> choose(String label) async {
          await tester.tap(find.byType(PopupMenuButton<String>));
          await tester.pumpAndSettle();
          await tester.tap(find.text(label).last);
          await tester.pumpAndSettle();
        }

        await choose('Add a page note');
        await tester.enterText(find.byType(TextField).last, 'Keep this');
        await tester.pump();
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        for (var i = 0; i < 100; i++) {
          if ((await repo.load()).documents.single.notes.isNotEmpty) break;
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect((await repo.load()).documents.single.notes, hasLength(1));
        await choose('Save copy with highlights');
        await tester.tap(find.text('Add to library'));
        await tester.pump();
        for (var i = 0; i < 100; i++) {
          if ((await repo.load()).documents.length == 2) break;
          await tester.pump(const Duration(milliseconds: 100));
        }
        final copy = (await repo.load()).documents.singleWhere(
          (d) => d.id != document.id,
        );
        expect(copy.title, contains('highlighted'));
        expect(copy.pageCount, 3);
        expect(await repo.documentFile(document.id).readAsBytes(), bytes);
        expect(tester.takeException(), isNull);
        await open('ar', const Size(390, 844));
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is IconButton && w.tooltip == PaperStrings('ar')['newNote'],
          ),
          findsOneWidget,
        );
        expect(
          Directionality.of(tester.element(find.byType(ReaderScreen))),
          TextDirection.rtl,
        );
        await customize('ar');
        expect(tester.takeException(), isNull);
        await tester.tap(find.text(PaperStrings('ar')['cancel']));
        await tester.pumpAndSettle();
        expect((await LibraryRepository(dir).load()).settings.pinnedTools, 1);
        expect(await repo.documentFile(document.id).readAsBytes(), bytes);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      } finally {
        await tester.binding.setSurfaceSize(null);
        await dir.delete(recursive: true);
      }
    }, OfflineHttpOverrides()),
  );
}
