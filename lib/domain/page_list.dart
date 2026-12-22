// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

/// Reads a page list such as "1-3, 5" (Arabic digits and commas work too).
/// Returns the pages in order without repeats, or null when it is not a valid
/// list for a document with [pageCount] pages.
List<int>? parsePageList(String text, int pageCount) {
  final plain = String.fromCharCodes([
    for (final c in text.codeUnits)
      if (c >= 0x660 && c <= 0x669)
        c - 0x660 + 0x30
      else if (c == 0x60C)
        0x2C
      else if (c == 0x2013)
        0x2D
      else
        c,
  ]);
  final pages = <int>{};
  for (final part in plain.split(',')) {
    final match = RegExp(r'^\s*(\d{1,6})\s*(?:-\s*(\d{1,6})\s*)?$')
        .firstMatch(part);
    if (match == null) return null;
    final first = int.parse(match[1]!);
    final last = match[2] == null ? first : int.parse(match[2]!);
    if (first < 1 || last < first || last > pageCount) return null;
    for (var page = first; page <= last; page++) {
      pages.add(page);
    }
  }
  return pages.toList()..sort();
}
