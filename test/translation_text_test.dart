// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cave_paper/domain/translation_text.dart';
import 'package:cave_paper/services/text_translator.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the direction follows the letters', () {
    expect(
      translationDirection('Hello there'),
      TranslationDirection.englishToArabic,
    );
    expect(
      translationDirection('مرحبا بكم'),
      TranslationDirection.arabicToEnglish,
    );
    expect(
      translationDirection('يستخدم الفريق برنامج Microsoft Word كل يوم'),
      TranslationDirection.arabicToEnglish,
    );
    expect(
      translationDirection('The word سلام means peace in Arabic'),
      TranslationDirection.englishToArabic,
    );
    expect(translationDirection('12 + 30 = 42'), isNull);
    expect(translationDirection('١٢٣، ٤٥'), isNull);
    expect(translationDirection(''), isNull);
  });

  test('printed lines become whole paragraphs', () {
    expect(
      translationParagraphs(
        'The tenant must give\r\nwritten notice.\n\n  \nSecond   part\n',
      ),
      ['The tenant must give written notice.', 'Second part'],
    );
    expect(
      translationParagraphs('photo-\nsynthesis and photo\u0002\nsynthesis'),
      ['photosynthesis and photosynthesis'],
    );
    // A dash that belongs to a name or number stays.
    expect(translationParagraphs('Al-\nHasan 2020-\n2021'), [
      'Al- Hasan 2020- 2021',
    ]);
    expect(translationParagraphs('List:\n• one\n• two\n1. three\n٢. أربعة'), [
      'List:',
      '• one',
      '• two',
      '1. three',
      '٢. أربعة',
    ]);
    expect(translationParagraphs(' \n\u0000 '), isEmpty);
  });

  test('the bundled models are the recorded ones', () {
    final record = jsonDecode(
      File('docs/translation-models.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final listed = {
      for (final file in (record['files'] as List).cast<Map<String, dynamic>>())
        file['file'] as String: file,
    };
    expect(listed.keys, [for (final n in TextTranslator.files.keys) '$n.gzip']);
    for (final MapEntry(key: name, value: (size, hash))
        in TextTranslator.files.entries) {
      final entry = listed['$name.gzip']!;
      expect((entry['unpackedBytes'], entry['unpackedSha256']), (size, hash));
      final packed = File('assets/translation/$name.gzip').readAsBytesSync();
      expect(sha256.convert(packed).toString(), entry['sha256']);
    }
  });

  test('the engine gets the file endings it accepts', () {
    // It stops the whole app on any other ending.
    final config = TextTranslator.engineConfig(
      "/data/it's here",
      TranslationDirection.arabicToEnglish,
    );
    expect(config, contains("models: ['/data/it''s here/ar-en.model.bin']"));
    expect(RegExp(r'ar-en\.vocabulary\.spm').allMatches(config), hasLength(2));
    for (final name in TextTranslator.files.keys) {
      expect(name, matches(RegExp(r'\.(bin|spm)$')));
    }
  });

  test('a damaged model is refused and leaves no file', () async {
    final folder = await Directory.systemTemp.createTemp('paper-translate-');
    addTearDown(() => folder.delete(recursive: true));
    final path = '${folder.path}/ar-en.model.bin';
    TransferableTypedData packed() => TransferableTypedData.fromList([
      Uint8List.fromList(gzip.encode(utf8.encode('model'))),
    ]);
    expect(
      () => TextTranslator.unpackModel(packed(), path, 'not the hash'),
      throwsFormatException,
    );
    expect(folder.listSync(), isEmpty);
    TextTranslator.unpackModel(
      packed(),
      path,
      sha256.convert(utf8.encode('model')).toString(),
    );
    expect(File(path).readAsStringSync(), 'model');
    expect(folder.listSync(), hasLength(1));
  });
}
