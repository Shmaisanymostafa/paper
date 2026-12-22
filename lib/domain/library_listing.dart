// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'library.dart';

enum LibrarySort {
  recent('librarySortRecent'),
  title('librarySortTitle'),
  newest('librarySortNewest');

  const LibrarySort(this.label);
  final String label;
}

final _arabicMarks = RegExp('[\u0610-\u061a\u0640\u064b-\u065f\u0670]');
const _arabicLetters = {
  'أ': 'ا',
  'إ': 'ا',
  'آ': 'ا',
  'ٱ': 'ا',
  'ى': 'ي',
  'ئ': 'ي',
  'ؤ': 'و',
  'ة': 'ه',
};
final _arabicVariants = RegExp('[${_arabicLetters.keys.join()}]');

/// Search form: ignores case, Arabic vowel marks, tatweel and letter variants
/// people commonly type interchangeably. Never shown or stored.
String searchForm(String text) => text
    .toLowerCase()
    .replaceAll(_arabicMarks, '')
    .replaceAllMapped(_arabicVariants, (m) => _arabicLetters[m[0]]!);

/// Presentation-only filtering and stable ordering, never a metadata mutation.
List<PaperDocument> libraryListing(
  Iterable<PaperDocument> documents, {
  required String query,
  required LibrarySort sort,
  bool favoritesOnly = false,
}) {
  final needle = searchForm(query.trim());
  final result = documents
      .where((d) => !favoritesOnly || d.favorite)
      .where((d) => searchForm(d.title).contains(needle))
      .toList();
  result.sort((a, b) {
    final order = switch (sort) {
      LibrarySort.recent => (b.lastOpenedAt ?? b.importedAt).compareTo(
        a.lastOpenedAt ?? a.importedAt,
      ),
      LibrarySort.title => a.title.toLowerCase().compareTo(
        b.title.toLowerCase(),
      ),
      LibrarySort.newest => b.importedAt.compareTo(a.importedAt),
    };
    return order != 0 ? order : a.id.compareTo(b.id);
  });
  return result;
}
