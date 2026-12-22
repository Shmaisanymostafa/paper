import 'package:flutter_test/flutter_test.dart';
import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/domain/library_listing.dart';
import 'package:cave_paper/domain/page_edit.dart';
import 'package:cave_paper/domain/page_display.dart';
import 'package:cave_paper/ui/strings.dart';

final a = 'a' * 64, b = 'b' * 64;

List<(String, int, int)> pages(PageEditPlan plan) => [
  for (final p in plan.pages) (p.documentId == a ? 'a' : 'b', p.page, p.turns),
];

void main() {
  group('PageEditPlan', () {
    test('starts as the original and edits never mutate earlier plans', () {
      final original = PageEditPlan.of(a, 3);
      expect(original.isOriginal(a, 3), isTrue);
      expect(pages(original), [('a', 1, 0), ('a', 2, 0), ('a', 3, 0)]);

      final keys = original.pages.map((p) => p.key).toList();
      final rotated = original.rotate({keys[1]}, 1).rotate({keys[1]}, 1);
      expect(pages(rotated)[1], ('a', 2, 2));
      expect(
        rotated.rotate({keys[1]}, 3).rotate({keys[1]}, 3).pages[1].turns,
        0,
      );
      expect(rotated.isOriginal(a, 3), isFalse);

      final moved = original.move(0, 2);
      expect(pages(moved).map((p) => p.$2), [2, 3, 1]);
      expect(moved.move(2, 0).isOriginal(a, 3), isTrue);

      expect(pages(original.remove({keys[0]})).map((p) => p.$2), [2, 3]);
      expect(pages(original.keepOnly({keys[2], keys[0]})).map((p) => p.$2), [
        1,
        3,
      ]);
      expect(pages(original.reversed()).map((p) => p.$2), [3, 2, 1]);
      // The first plan is untouched by everything above.
      expect(original.isOriginal(a, 3), isTrue);
    });

    test('merging appends pages with keys that never collide', () {
      final merged = PageEditPlan.of(a, 2).append(b, 2);
      expect(pages(merged), [
        ('a', 1, 0),
        ('a', 2, 0),
        ('b', 1, 0),
        ('b', 2, 0),
      ]);
      expect(merged.documentIds, {a, b});
      final keys = merged.pages.map((p) => p.key).toSet();
      expect(keys.length, 4);
      final again = merged.remove({merged.pages.last.key}).append(b, 1);
      expect(again.pages.map((p) => p.key).toSet().length, again.length);
    });

    test('rejects bad counts, moves and oversized merges', () {
      expect(
        () => PageEditPlan.of(a, 0),
        throwsA(isA<LibraryFormatException>()),
      );
      expect(
        () => PageEditPlan.of(a, 2001),
        throwsA(isA<LibraryFormatException>()),
      );
      final plan = PageEditPlan.of(a, 2);
      expect(() => plan.move(0, 2), throwsA(isA<LibraryFormatException>()));
      expect(() => plan.move(-1, 0), throwsA(isA<LibraryFormatException>()));
      expect(
        () => PageEditPlan.of(a, 1500).append(b, 600),
        throwsA(isA<LibraryFormatException>()),
      );
    });

    test('edited titles keep one .pdf and stay within the title limit', () {
      expect(editedTitle('Report.pdf', 'edited'), 'Report (edited).pdf');
      expect(editedTitle('Notes', 'معدّل'), 'Notes (معدّل).pdf');
      expect(editedTitle('${'x' * 239}.PDF', 'edited').length, lessThan(240));
    });
  });

  group('library metadata', () {
    test('favourite and page count round-trip, and old data still loads', () {
      final doc = PaperDocument(
        id: a,
        title: 'A.pdf',
        byteLength: 8,
        importedAt: DateTime.utc(2026),
        lastPage: 5,
        pageCount: 9,
        favorite: true,
      );
      final back = PaperDocument.fromJson(doc.toJson());
      expect(back.favorite, isTrue);
      expect(back.pageCount, 9);
      expect(back.progress, 0.5);
      final old = doc.toJson()
        ..remove('favorite')
        ..remove('pageCount');
      final legacy = PaperDocument.fromJson(old);
      expect(legacy.favorite, isFalse);
      expect(legacy.pageCount, isNull);
      expect(legacy.progress, isNull);
      expect(
        () => PaperDocument.fromJson({...doc.toJson(), 'favorite': 'yes'}),
        throwsA(isA<LibraryFormatException>()),
      );
      expect(
        () => PaperDocument.fromJson({...doc.toJson(), 'pageCount': 0}),
        throwsA(isA<LibraryFormatException>()),
      );
      expect(doc.copyWith(pageCount: 1, lastPage: 1).progress, 1);
    });

    test('night pages and two pages from beta 5 become page display', () {
      final beta5 = const PaperSettings().toJson()
        ..remove('darkPages')
        ..remove('pageSpread')
        ..addAll({'nightPages': true, 'twoPages': true});
      final english = PaperSettings.fromJson(beta5);
      expect(english.darkPages, isTrue);
      expect(english.pageSpread, PageSpread.facing);
      final arabic = PaperSettings.fromJson({...beta5, 'language': 'ar'});
      expect(arabic.pageSpread, PageSpread.facingRightToLeft);
      final off = PaperSettings.fromJson({
        ...beta5,
        'nightPages': false,
        'twoPages': false,
      });
      expect(off.darkPages, isFalse);
      expect(off.pageSpread, PageSpread.single);
      expect(
        () => PaperSettings.fromJson({...beta5, 'nightPages': 1}),
        throwsA(isA<LibraryFormatException>()),
      );
    });

    test('favourites filter keeps the chosen order', () {
      PaperDocument doc(String id, String title, bool favorite) =>
          PaperDocument(
            id: id * 64,
            title: title,
            byteLength: 8,
            importedAt: DateTime.utc(2026),
            favorite: favorite,
          );
      final docs = [
        doc('a', 'Zulu', true),
        doc('b', 'Beta', false),
        doc('c', 'Alpha', true),
      ];
      expect(
        libraryListing(
          docs,
          query: '',
          sort: LibrarySort.title,
          favoritesOnly: true,
        ).map((d) => d.title),
        ['Alpha', 'Zulu'],
      );
    });
  });

  test('new strings exist in English and Arabic', () {
    for (final key in PaperStrings.en.keys) {
      expect(PaperStrings.ar.containsKey(key), isTrue, reason: key);
    }
    for (final key in [
      'editPages',
      'darkPages',
      'pageDisplay',
      'pageOf',
      'deviceSortModified',
      'favoritesOnly',
    ]) {
      expect(PaperStrings.en[key], isNotEmpty);
    }
  });
}
