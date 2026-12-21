# Changelog

## 0.1.0-beta.1 - unreleased source

- Implement offline managed imports, reader controls, search and outline.
- Add saved bookmarks, local notes/highlights and fingerprinted annotation JSON.
- Add English/Arabic, IBM Plex and light/dark/system modes.
- Add file-integrity, serialized metadata and corruption-recovery safeguards.
- Add unit/widget/native test sources and development/license tools.
- Flutter compilation, native packaging, complete license audit and public
  repository publication remain blocked or unverified. No installer released.

## Unreleased — 2026-11-17
- Explicit native PDF sharing with optional separate annotation JSON on Android,
  iOS, macOS and Windows, bilingual privacy warning, safe filenames and interrupted
  navigation protection. PDF password protection and original bytes are preserved.
- Added eight sharing regression tests; macOS PDFium sample integration now passes.
- No beta publication or claim of native share-sheet/device acceptance yet.

- Fixed first-run native cache creation after manual macOS share testing; added
  real native cache-provider coverage and a missing-directory regression.
- Added explicit offline system printing on Apple/Android for unchanged,
  uniform-size, unprotected PDFs up to 64 MiB; sidecar notes excluded. Eight safety
  tests and macOS sample print-preview/cancel acceptance pass. Windows/Linux
  printing and all installer publication remain blocked pending native review.

## Unreleased — 2026-12-21
- A PDF opened from the system now appears at once, even while another is open.
- Save selected pages works when only the chosen file is writable, as in the
  macOS sandbox. It still never replaces an existing file.
- Old shared PDF copies are deleted from the cache after 24 hours.
- Android opts out of cloud backup, and release builds never use the debug key.
- A first start follows the device language (English or Arabic).
- Library search ignores Arabic letter variants, vowel marks and tatweel.
- Notes are listed by page.
- The reading position is saved apart from the recovery snapshots.
- GitHub Actions checks every pull request and builds all five platforms.
- PDFs that forbid copying are respected even when they allow printing. Fixed by
  pdfrx 3.8.1, which needs Flutter 3.50.
- Highlights and notes can be saved into a separate PDF for other readers.
- Added dark pages and two-page view, including right to left.
- Chosen PDFs can be added from a folder on macOS, Windows and Linux.
