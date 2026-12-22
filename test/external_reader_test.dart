import 'dart:convert';
import 'dart:io';

import 'package:cave_paper/data/external_documents.dart';
import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/ui/library_screen.dart';
import 'package:cave_paper/ui/strings.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('a second system-opened PDF shows above the open reader', (
    tester,
  ) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('paper-external-'),
    ))!;
    addTearDown(() => tester.runAsync(() => dir.delete(recursive: true)));
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      ExternalDocuments.channel,
      (call) async => call.method == 'ready' ? <String>[] : null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(ExternalDocuments.channel, null),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryScreen(
          repository: LibraryRepository(Directory('${dir.path}/library')),
          settings: const PaperSettings(),
          onSettingsChanged: (_) async {},
          strings: const PaperStrings('en'),
          readerBuilder: (doc) =>
              Scaffold(appBar: AppBar(title: Text('Reading ${doc.title}'))),
        ),
      ),
    );

    Future<void> open(String name) async {
      final file = File('${dir.path}/$name');
      await tester.runAsync(() async {
        await file.writeAsBytes(utf8.encode('%PDF-1.7\n$name\n%%EOF'));
        await messenger.handlePlatformMessage(
          ExternalDocuments.channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('open', file.path),
          ),
          (_) {},
        );
      });
      for (var i = 0; i < 50; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    await open('first.pdf');
    expect(find.text('Reading first.pdf'), findsOneWidget);
    await open('second.pdf');
    expect(find.text('Reading second.pdf'), findsOneWidget);
    // Opening the PDF already in front must not stack another copy of it.
    await open('second.pdf');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Reading first.pdf'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('Reading'), findsNothing);
  });
}
