import 'dart:io';
import 'dart:ui';

import 'package:cave_paper/data/library_repository.dart';
import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('first supported device language is used', () {
    expect(preferredLanguage(const [Locale('ar', 'LB')]), 'ar');
    expect(preferredLanguage(const [Locale('fr'), Locale('ar')]), 'ar');
    expect(preferredLanguage(const [Locale('en'), Locale('ar')]), 'en');
    expect(preferredLanguage(const [Locale('fr')]), 'en');
    expect(preferredLanguage(const []), 'en');
  });

  test('device language never overrides a saved choice', () async {
    final dir = await Directory.systemTemp.createTemp('paper-language-');
    addTearDown(() => dir.delete(recursive: true));
    final repo = LibraryRepository(dir, defaultLanguage: 'ar');
    expect((await repo.load()).settings.language, 'ar');
    await repo.setSettings(const PaperSettings(language: 'en'));
    expect((await repo.load()).settings.language, 'en');
  });
}
