import 'dart:io';

import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/domain/line_focus.dart';
import 'package:cave_paper/domain/page_marks.dart';
import 'package:flutter_test/flutter_test.dart';

PageLines _lines(List<PageBox> pieces, {bool rtl = false}) =>
    PageLines.fromPieces(pieces, width: 600, height: 800, rtl: rtl);

/// Words of 40 points with spaces of 5, from [left] up to [right].
List<PageBox> _words(double left, double right, double top, {double h = 12}) =>
    [
      for (var x = left; x < right; x += 45)
        PageBox(x, top, x + 40 > right ? right - x : 40, h),
    ];

List<(double, double)> _places(PageLines page) => [
  for (final l in page.lines) (l.box.left, l.box.top),
];

void main() {
  test('words in any order become lines from top to bottom', () {
    final page = _lines([
      ..._words(50, 550, 140),
      ..._words(50, 550, 100).reversed,
      ..._words(50, 300, 120),
    ]);
    expect(_places(page), [(50, 100), (50, 120), (50, 140)]);
    for (final line in page.lines) {
      expect(line.clear.left, 0);
      expect(line.clear.right, 600);
      expect(line.clear.top, lessThan(line.box.top));
    }
    // The clear band stays out of the next line.
    expect(page.lines[0].clear.bottom, lessThan(120));
  });

  test('columns are read one after the other, right to left in Arabic', () {
    final columns = [
      ..._words(50, 550, 40, h: 20),
      for (var i = 0; i < 6; i++) ...[
        ..._words(50, 280, 100 + i * 20),
        // Columns rarely line up exactly.
        ..._words(320, 550, 107 + i * 20),
      ],
      ..._words(250, 350, 300),
    ];
    final page = _lines(columns);
    expect(_places(page), [
      (50, 40),
      for (var i = 0; i < 6; i++) (50, 100 + i * 20),
      for (var i = 0; i < 6; i++) (320, 107 + i * 20),
      (250, 300),
    ]);
    expect(page.lines[0].clear.width, 600);
    expect(page.lines[1].clear.right, inInclusiveRange(280, 320));
    expect(page.lines[7].clear.left, inInclusiveRange(280, 320));
    final arabic = _lines(columns, rtl: true);
    expect(arabic.lines[1].box.left, 320);
    expect(arabic.lines[7].box.left, 50);
  });

  test('a table of contents keeps page numbers on their lines', () {
    final page = _lines([
      for (var i = 0; i < 8; i++) ...[
        ..._words(50, 200 + i * 10, 100 + i * 20),
        PageBox(530, 100 + i * 20, 12, 12),
      ],
    ]);
    expect(page.lines, hasLength(8));
    expect(page.lines.first.box.right, 542);
  });

  test('raised numbers, drop capitals, sideways notes and specks add no '
      'lines', () {
    final page = _lines([
      const PageBox(50, 100, 30, 34),
      ..._words(85, 550, 100),
      ..._words(85, 550, 120),
      ..._words(50, 550, 140),
      const PageBox(551, 138, 5, 7),
      const PageBox(10, 90, 14, 300),
      const PageBox(300, 500, 2, 2),
    ]);
    expect([for (final l in page.lines) l.box.top], [100, 120, 138]);
  });

  test('three lines stay within the column and near the line', () {
    final page = _lines([
      for (var i = 0; i < 4; i++) ...[
        ..._words(50, 280, 100 + i * 20),
        ..._words(320, 550, 100 + i * 20),
      ],
      ..._words(50, 550, 500),
    ]);
    final middle = page.clearArea(1, 3);
    expect(middle.top, page.lines[0].clear.top);
    expect(middle.bottom, page.lines[2].clear.bottom);
    expect(page.clearArea(1, 1).height, lessThan(middle.height / 2));
    // The last line of a column is not joined to the top of the next one.
    expect(page.clearArea(3, 3).right, page.lines[3].clear.right);
    expect(page.clearArea(3, 3).top, page.lines[2].clear.top);
    expect(page.clearArea(8, 3).top, page.lines[8].clear.top);
  });

  test('pages without lines get even steps', () {
    expect(_lines(const []).lines, isEmpty);
    final steps = PageLines.steps(600, 720);
    expect(steps.plain, isTrue);
    expect(steps.lines.first.box.top, 0);
    expect(steps.lines.last.box.bottom, closeTo(720, 0.001));
  });

  test('scrolling reaches every place, and back again', () {
    for (final (end, screen) in [(5000.0, 800.0), (300.0, 800.0)]) {
      var last = double.negativeInfinity;
      for (var top = -50.0; top <= end; top += 10) {
        final at = focusPosition(
          top: top,
          start: -50,
          end: end,
          screen: screen,
        );
        expect(at, greaterThan(last));
        expect(at, inInclusiveRange(top, top + screen));
        expect(
          scrollForFocus(position: at, start: -50, end: end, screen: screen),
          closeTo(top, 0.001),
        );
        last = at;
      }
      expect(
        focusPosition(top: -50, start: -50, end: end, screen: screen),
        -50,
      );
      expect(
        focusPosition(top: end, start: -50, end: end, screen: screen),
        end + screen,
      );
    }
  });

  test('the nearest line is chosen, in the column being read', () {
    final lines = [
      for (var i = 0; i < 5; i++) ...[
        (box: PageBox(50, 100 + i * 20, 200, 12), id: i),
        (box: PageBox(300, 107 + i * 20, 200, 12), id: 10 + i),
      ],
    ];
    expect(lineAt(lines, position: 125), 1);
    expect(
      lineAt(lines, position: 125, near: const PageBox(300, 100, 200, 12)),
      11,
    );
    expect(
      lineAt(lines, position: 900, near: const PageBox(50, 0, 200, 12)),
      4,
    );
    expect(lineAt(const [], position: 1), isNull);
  });

  test('settings are kept, checked and safe for older versions', () async {
    final dir = await Directory.systemTemp.createTemp('paper-lines-');
    addTearDown(() => dir.delete(recursive: true));
    final repo = LibraryRepository(dir);
    await repo.setLineFocus(dimness: 0.45);
    await repo.setLineFocus(darkDimness: 0.9, lineCount: 3);
    await repo.setPinnedTools(256 | 3);
    final settings = (await LibraryRepository(dir).load()).settings;
    expect(settings.lineDimness, 0.45);
    expect(settings.darkLineDimness, 0.9);
    expect(settings.focusLineCount, 3);
    expect(settings.pinnedTools, 256 | 3);
    final json = settings.toJson();
    // Older versions refuse the whole library when this is above 255.
    expect(json['pinnedTools'], 3);
    for (final bad in [
      {'lineDimness': 1},
      {'darkLineDimness': 'dark'},
      {'focusLineCount': 2},
      {'lineFocusPinned': 1},
    ]) {
      expect(
        () => PaperSettings.fromJson({...json, ...bad}),
        throwsA(isA<LibraryFormatException>()),
      );
    }
    expect(
      () => repo.setLineFocus(lineCount: 2),
      throwsA(isA<LibraryFormatException>()),
    );
    expect(
      () => repo.setPinnedTools(512),
      throwsA(isA<LibraryFormatException>()),
    );
  });
}
