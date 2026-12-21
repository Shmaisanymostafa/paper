import 'dart:convert';
import 'dart:io';

import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/ui/library_screen.dart';
import 'package:cave_paper/ui/strings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('only chosen folder PDFs are added and failures are reported', (
    tester,
  ) async {
    const s = PaperStrings('en');
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('paper-folder-import-'),
    ))!;
    addTearDown(() => tester.runAsync(() => dir.delete(recursive: true)));
    final folder = Directory('${dir.path}/picked');
    await tester.runAsync(() async {
      await folder.create();
      for (final name in ['a.pdf', 'b.pdf', 'skipped.pdf']) {
        await File('${folder.path}/$name')
            .writeAsBytes(utf8.encode('%PDF-1.7\n$name\n%%EOF'));
      }
      await File('${folder.path}/fake.pdf').writeAsString('not a PDF at all');
    });
    final repo = LibraryRepository(Directory('${dir.path}/library'));
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryScreen(
          repository: repo,
          settings: const PaperSettings(),
          onSettingsChanged: (_) async {},
          strings: s,
          pickFolder: () async => folder.path,
        ),
      ),
    );
    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(finder, findsOneWidget);
    }

    await waitFor(find.text(s['folderOpen']));
    await tester.tap(find.text(s['folderOpen']));
    await waitFor(find.text(s['fileAccessChoose']));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text(s['fileAccessChoose']));
    await waitFor(find.text('a.pdf'));
    await tester.pump(const Duration(milliseconds: 500));
    for (final name in ['a.pdf', 'b.pdf', 'fake.pdf']) {
      await tester.tap(find.text(name));
      await tester.pump();
    }
    await tester.tap(find.text(s['folderSelectConfirm']));
    await waitFor(
      find.text(
        s['folderAddedSome']
            .replaceAll('{added}', '2')
            .replaceAll('{failed}', '1'),
      ),
    );
    final state = (await tester.runAsync(repo.load))!;
    expect(state.documents.map((d) => d.title), ['a.pdf', 'b.pdf']);
    expect(find.text('skipped.pdf'), findsNothing);
  }, skip: Platform.isAndroid || Platform.isIOS);
}
