// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:async';

import 'package:cave_paper/domain/translation_text.dart';
import 'package:cave_paper/services/text_translator.dart';
import 'package:cave_paper/ui/strings.dart';
import 'package:cave_paper/ui/translation_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FakeTranslator extends TextTranslator {
  final calls = <(String, TranslationDirection, Completer<List<String>>)>[];

  @override
  Future<List<String>> translate(
    List<String> paragraphs,
    TranslationDirection direction,
  ) {
    final reply = Completer<List<String>>();
    calls.add((paragraphs.single, direction, reply));
    return reply.future;
  }

  void answer(String text) => calls.last.$3.complete([text]);
}

void main() {
  Future<_FakeTranslator> open(
    WidgetTester tester,
    String text, {
    String language = 'en',
    double scale = 1,
  }) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final translator = _FakeTranslator();
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => Directionality(
          textDirection: language == 'ar'
              ? TextDirection.rtl
              : TextDirection.ltr,
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTranslationSheet(
                context,
                text: text,
                strings: PaperStrings(language),
                translator: translator,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return translator;
  }

  testWidgets('shows each paragraph as it is ready, then copies them all', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    final s = PaperStrings('en');
    final translator = await open(tester, 'One\n\nTwo');
    IconButton copy() =>
        tester.widget(find.widgetWithIcon(IconButton, Icons.copy));
    expect(find.text(s['translateToArabic']), findsOneWidget);
    expect(find.text(s['translateWorking']), findsOneWidget);
    translator.answer('واحد');
    await tester.pumpAndSettle();
    final shown = tester.widget<SelectableText>(
      find.widgetWithText(SelectableText, 'واحد'),
    );
    expect(shown.textDirection, TextDirection.rtl);
    expect(copy().onPressed, isNull);
    translator.answer('اثنان');
    await tester.pumpAndSettle();
    expect(find.text(s['translateWorking']), findsNothing);
    expect(find.text('واحد\n\nاثنان'), findsOneWidget);
    copy().onPressed!();
    await tester.pumpAndSettle();
    expect(copied, 'واحد\n\nاثنان');
    expect(find.byType(TranslationSheet), findsNothing);
    expect(find.text(s['copied']), findsOneWidget);
  });

  testWidgets('switching direction drops the answer still on its way', (
    tester,
  ) async {
    final translator = await open(tester, 'مرحبا');
    expect(translator.calls.single.$2, TranslationDirection.arabicToEnglish);
    await tester.tap(find.byIcon(Icons.swap_horiz));
    await tester.pumpAndSettle();
    expect(translator.calls.last.$2, TranslationDirection.englishToArabic);
    translator.calls.first.$3.complete(['Hello']);
    await tester.pumpAndSettle();
    expect(find.text('Hello'), findsNothing);
    translator.answer('أهلا');
    await tester.pumpAndSettle();
    expect(find.text('أهلا'), findsOneWidget);
  });

  testWidgets('a failure keeps what is done and can be tried again', (
    tester,
  ) async {
    final s = PaperStrings('en');
    final translator = await open(tester, 'One\n\nTwo');
    translator.answer('واحد');
    await tester.pumpAndSettle();
    translator.calls.last.$3.completeError(StateError('stopped'));
    await tester.pumpAndSettle();
    expect(find.text(s['translateFailed']), findsOneWidget);
    await tester.tap(find.text(s['translateRetry']));
    await tester.pumpAndSettle();
    expect(find.text(s['translateFailed']), findsNothing);
    expect(translator.calls.map((c) => c.$1), ['One', 'Two', 'Two']);
    translator.answer('اثنان');
    await tester.pumpAndSettle();
    expect(find.text('واحد\n\nاثنان'), findsOneWidget);
  });

  testWidgets('closing the sheet stops the rest of a long text', (
    tester,
  ) async {
    final translator = await open(tester, 'One\n\nTwo');
    Navigator.pop(tester.element(find.byType(TranslationSheet)));
    await tester.pumpAndSettle();
    translator.answer('واحد');
    await tester.pumpAndSettle();
    expect(translator.calls, hasLength(1));
  });

  testWidgets('says so when there is nothing to translate', (tester) async {
    final translator = await open(tester, '12 + 30');
    expect(find.text(PaperStrings('en')['translateNoText']), findsOneWidget);
    expect(translator.calls, isEmpty);
  });

  for (final language in ['en', 'ar']) {
    testWidgets('$language fits a small phone with large text', (tester) async {
      final s = PaperStrings(language);
      final translator = await open(
        tester,
        'word ' * 2100,
        language: language,
        scale: 2,
      );
      expect(translator.calls.single.$1.length, lessThanOrEqualTo(10000));
      translator.answer('كلمة ' * 1000);
      await tester.pumpAndSettle();
      expect(find.textContaining(s['translateCut']), findsOneWidget);
      await tester.ensureVisible(find.text(s['translateOriginal']));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s['translateOriginal']));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
