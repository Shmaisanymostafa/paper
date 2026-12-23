// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

/// The two directions the bundled models translate.
enum TranslationDirection {
  arabicToEnglish('ar-en'),
  englishToArabic('en-ar');

  const TranslationDirection(this.id);

  /// Also the start of the model file names in `assets/translation`.
  final String id;

  bool get toArabic => this == englishToArabic;
}

final _arabic = RegExp(
  r'[\u0620-\u064A\u066E-\u06D3\uFB50-\uFDFF\uFE70-\uFEFC]',
);
final _latin = RegExp(r'[A-Za-z\u00C0-\u024F]');

/// Picks the direction from the letters in [text]: mostly Arabic text becomes
/// English, and the other way round. Null when it has no letters of either.
TranslationDirection? translationDirection(String text) {
  final arabic = _arabic.allMatches(text).length;
  final latin = _latin.allMatches(text).length;
  if (arabic == 0 && latin == 0) return null;
  // Arabic letters carry more of a word than Latin ones, and Arabic text often
  // quotes English names, so a near tie counts as Arabic.
  return arabic * 3 >= latin * 2
      ? TranslationDirection.arabicToEnglish
      : TranslationDirection.englishToArabic;
}

/// Turns text taken from a PDF, which breaks at the end of every printed line,
/// back into paragraphs, so that sentences are translated whole.
List<String> translationParagraphs(String text) {
  final clean = text
      .replaceAll(RegExp(r'\r\n?|[\u000B\u000C\u0085\u2028\u2029]'), '\n')
      // PDFium marks a word that was hyphenated at a line end with U+FFFE/U+0002.
      .replaceAll(RegExp(r'[\u0002\u00AD\uFFFE]\s*'), '')
      .replaceAllMapped(
        RegExp(r'([a-z])[-\u2010]\n([a-z])'),
        (m) => '${m[1]}${m[2]}',
      )
      .replaceAll(RegExp(r'[\u0000-\u0008\u000E-\u001F\u007F]'), '');
  return [
    for (final paragraph in clean.split(
      // An empty line, or a line that starts a list item.
      RegExp(
        r'\n[ \t]*\n\s*|\n(?=\s*(?:[•▪◦‣*\-–]|[0-9\u0660-\u0669]{1,3}[.)])\s)',
      ),
    ))
      if (paragraph.replaceAll(RegExp(r'\s+'), ' ').trim() case final line
          when line.isNotEmpty)
        line,
  ];
}
