// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

/// How the reader arranges and colors pages. Display only: never changes a PDF.
enum PageSpread {
  single,
  facing,

  /// First page of each pair on the right, as in Arabic books. A PDF's own
  /// reading direction is not detected, so this is an explicit choice.
  facingRightToLeft,
}

/// The page the previous/next buttons go to, or null at either end. With facing
/// pages the first page stands alone as a cover, then 2-3, 4-5 and so on.
int? adjacentPage(
  int page, {
  required bool forward,
  required int pageCount,
  required PageSpread spread,
}) {
  final int target;
  if (spread == PageSpread.single) {
    target = forward ? page + 1 : page - 1;
  } else {
    final first = page <= 1 ? 1 : page - page % 2;
    target = switch ((forward, first)) {
      (true, 1) => 2,
      (true, _) => first + 2,
      (false, 2) => 1,
      (false, _) => first - 2,
    };
  }
  return target < 1 || target > pageCount ? null : target;
}
