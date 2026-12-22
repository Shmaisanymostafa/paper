import 'dart:convert';
import 'dart:io';

import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/domain/library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  late LibraryRepository repo;
  late PaperDocument doc;
  File positions() => File('${temp.path}/positions.json');
  Future<List<String>> snapshots() async => [
    await for (final entry in temp.list())
      if (entry.uri.pathSegments.last.startsWith('state-')) entry.path,
  ]..sort();
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('paper-position-');
    repo = LibraryRepository(temp);
    doc = await repo.importPdf(
      name: 'Report.pdf',
      bytes: Stream.value(utf8.encode('%PDF-1.7\nposition fixture\n%%EOF')),
    );
  });
  tearDown(() => temp.delete(recursive: true));

  test('page turns are remembered without using recovery snapshots', () async {
    final before = await snapshots();
    final opened = DateTime.utc(2026, 5, 4);
    await repo.savePosition(doc.id, openedAt: opened);
    for (var page = 2; page <= 9; page++) {
      await repo.savePosition(doc.id, page: page);
    }
    expect(await snapshots(), before);
    final reopened = (await LibraryRepository(temp).load()).find(doc.id)!;
    expect(reopened.lastPage, 9);
    expect(reopened.lastOpenedAt, opened);
  });

  test('later edits keep the position and stay readable without it', () async {
    await repo.savePosition(doc.id, page: 7);
    await repo.updateDocument(doc.id, (d) => d.copyWith(bookmarks: [3]));
    await positions().delete();
    final state = (await repo.load()).find(doc.id)!;
    expect(state.bookmarks, [3]);
    expect(state.lastPage, 7);
  });

  test('a page set through a document edit wins over an older one', () async {
    await repo.savePosition(doc.id, page: 7);
    await repo.updateDocument(doc.id, (d) => d.copyWith(lastPage: 2));
    expect((await repo.load()).find(doc.id)!.lastPage, 2);
  });

  test('damaged positions never block the library', () async {
    for (final text in [
      'not json',
      '[]',
      '{"version":1,"positions":[]}',
      '{"version":1,"positions":{"${doc.id}":{"page":0}}}',
      '{"version":1,"positions":{"${doc.id}":{"page":"4"},"x":{"page":2}}}',
    ]) {
      await positions().writeAsString(text);
      expect((await repo.load()).find(doc.id)!.lastPage, 1, reason: text);
    }
    await repo.savePosition(doc.id, page: 5);
    expect((await repo.load()).find(doc.id)!.lastPage, 5);
  });

  test('removing a document also forgets its position', () async {
    await repo.savePosition(doc.id, page: 5);
    await repo.removeDocument(doc.id);
    expect(await positions().readAsString(), isNot(contains(doc.id)));
    await expectLater(
      repo.savePosition(doc.id, page: 2),
      throwsA(isA<LibraryFormatException>()),
    );
  });
}
