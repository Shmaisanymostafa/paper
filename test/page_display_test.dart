import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/domain/page_display.dart';
import 'package:cave_paper/ui/page_display_dialog.dart';
import 'package:cave_paper/ui/strings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('previous and next move by page, or by pair in two-page view', () {
    List<int> walk(PageSpread spread, int count, {required bool forward}) {
      final visited = [forward ? 1 : count];
      while (true) {
        final next = adjacentPage(
          visited.last,
          forward: forward,
          pageCount: count,
          spread: spread,
        );
        if (next == null) return visited;
        visited.add(next);
      }
    }

    expect(walk(PageSpread.single, 3, forward: true), [1, 2, 3]);
    expect(walk(PageSpread.single, 3, forward: false), [3, 2, 1]);
    for (final spread in [PageSpread.facing, PageSpread.facingRightToLeft]) {
      expect(walk(spread, 6, forward: true), [1, 2, 4, 6]);
      expect(walk(spread, 5, forward: true), [1, 2, 4]);
      expect(walk(spread, 5, forward: false), [5, 2, 1]);
      expect(walk(spread, 1, forward: true), [1]);
    }
    expect(
      adjacentPage(1, forward: true, pageCount: 0, spread: PageSpread.single),
      isNull,
    );
  });

  test('display settings round-trip and default for older libraries', () {
    const settings = PaperSettings(
      pageSpread: PageSpread.facingRightToLeft,
      darkPages: true,
      highlightLinks: true,
    );
    final json = settings.toJson();
    final reopened = PaperSettings.fromJson(json);
    expect(reopened.pageSpread, PageSpread.facingRightToLeft);
    expect(reopened.darkPages, isTrue);
    expect(reopened.highlightLinks, isTrue);
    final older = PaperSettings.fromJson(
      {...json}
        ..remove('pageSpread')
        ..remove('darkPages')
        ..remove('highlightLinks'),
    );
    expect(older.pageSpread, PageSpread.single);
    expect(older.darkPages, isFalse);
    expect(older.highlightLinks, isFalse);
    expect(
      () => PaperSettings.fromJson({...json, 'highlightLinks': 'yes'}),
      throwsA(isA<LibraryFormatException>()),
    );
    expect(
      () => PaperSettings.fromJson({...json, 'pageSpread': 'sideways'}),
      throwsA(isA<LibraryFormatException>()),
    );
  });

  for (final language in ['en', 'ar']) {
    testWidgets('$language display choices save or cancel at 2x text', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final s = PaperStrings(language);
      PageDisplay? result;
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(language),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => result = await showDialog<PageDisplay>(
                context: context,
                builder: (_) => PageDisplayDialog(
                  initial: (
                    spread: PageSpread.single,
                    darkPages: false,
                    highlightLinks: false,
                  ),
                  strings: s,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tap('open');
      await tap(s['pageSpreadFacing']);
      await tap(s['cancel']);
      expect(result, isNull);
      await tap('open');
      await tap(s['pageSpreadFacingRtl']);
      await tap(s['darkPages']);
      await tap(s['highlightLinks']);
      await tap(s['save']);
      expect(result, (
        spread: PageSpread.facingRightToLeft,
        darkPages: true,
        highlightLinks: true,
      ));
      expect(tester.takeException(), isNull);
    });
  }
}
