# Architecture and data integrity

## Boundaries

The native Flutter app is the entire product. There are no accounts, remote
APIs, telemetry or server. pdfrx/PDFium renders locally. No PDFium V8/scripting
variant is requested. The source uses `PdfViewer.file` only; no URL loading,
dynamic font resolver, automatic external navigation or network document open
is exposed. Runtime Dart HTTP is refused through `HttpOverrides`. Native-library
behavior still needs traffic measurement on every release target.

## Import

The user picks a PDF through the system picker. The app streams into a randomly
named temporary file, enforces a byte limit, checks for a header in the first
1024 bytes, flushes the file, and computes SHA-256. A header is not a complete PDF
validity check: PDFium may still reject a malformed document. The original path
is not stored and the original file is never written or removed.

The app-managed filename is the validated 64-character content hash. Same bytes
deduplicate even if renamed; different bytes remain distinct even if named the
same. A failed metadata commit can leave an orphan imported copy, but cannot
damage the original. A reimport can recover it. Damaged managed copies are kept
under a `.damaged-*` filename instead of being silently overwritten.

## Metadata transactions

Updates serialize through a per-directory in-isolate queue plus OS advisory file
locking for other processes. The current snapshot is reread inside the lock, so
notes/bookmarks are merged against current state. A checksummed JSON envelope is
flushed to a temporary file, then renamed to an unused generation filename.
Three generations are normally retained. Unsupported future versions stop the
reader instead of falling back and overwriting newer data. A damaged generation
can fall back to an older valid one with a visible warning; this can lose the
last mutation, so users should back up the data directory.

The last page and last-opened time are kept in `positions.json`, replaced
atomically on each change, so turning pages does not use up the three recovery
generations. Its values override those in the snapshot. A missing or damaged
file falls back to the snapshot's position and never blocks the library.

Filesystem renames and flushes improve crash tolerance but are not proof of
power-loss durability on every filesystem. OS locks are advisory, not a defense
against another app running as the same user. Network/shared-folder library
access and multiple Flutter isolates writing the same root are not supported.

Removal commits the new index before deleting only the managed PDF. It also
requests removal of previous metadata generations to avoid resurrecting removed
notes from the ordinary local history. A failed cleanup is visible. This is not
secure disk erasure; system backups, damaged-copy evidence and storage snapshots
can retain bytes. Original source files always stay untouched.

## Notes and highlights

Each note has a random-suffixed ID, creation time, page and optional PDF-space
rectangles. Selection highlights use text-fragment geometry, not one rectangle
covering multiple columns. Rendering converts those coordinates through pdfrx's
rotation-aware conversion. Export is JSON containing the exact PDF fingerprint,
bookmarks and annotations. Import rejects different PDFs, bad geometry,
out-of-range pages, oversized payloads and conflicting IDs, and merges identical
retries without duplicates. No annotation is embedded, flattened or written into
the source PDF.

`PdfAnnotationWriter` writes them into a separate PDF as standard Highlight, Ink
and Text annotations through PDFium. It saves incrementally, so the original
bytes come first unchanged and the rest of the document is kept. It refuses
encrypted files and files over 64 MiB, and reopens the result. The copy goes into
the library or, on macOS/Linux, to a new file. Bookmarks are not included. Highlights do not hide or redact underlying text.

On macOS/Linux, annotation JSON and page-copy PDFs use the same exclusive
publisher: it resolves the destination parent, rejects library paths, fully
writes a private staged file, then uses POSIX `link()` to publish a new name
without replacing files, symlinks or hardlinks. The destination is never opened
for writing. Where the macOS sandbox refuses a staging folder beside the
chosen file, the new name is created exclusively and written directly: still
never a replacement, but not atomic. Windows/mobile annotation export uses an explicit clipboard dialog
until no-replace native publication is qualified there. Private staging and
ancestor directories are not a boundary against a hostile same-user process;
full power-loss durability is not claimed.

Sharing bounds and verifies the completed staged PDF against its fingerprint
before OS handoff. Preparation failures remove that operation's staging directory;
already handed-off files remain for OS consumers.

## Responsive UI

Desktop has a library rail and a reader tool panel. Narrow screens use a drawer
and bottom-sheet tools. Material localization and app strings follow English or
Arabic; PDFs retain their own layout and text direction. System/light/dark UI
does not invert or change document colors; **Dark pages** is a separate display
choice that recolors rendering only. Two-page view shows page 1 alone as a cover. IBM Plex is locally bundled. PDF font
substitution may differ from the authoring app and requires document testing.

## Extension points

Certificate-based digital signatures remain a separate milestone. Do not
implement them by painting a Flutter overlay and calling the PDF signed. Native
file-opening adapters and limited system printing exist in source and require
platform acceptance. No account/backend is needed for these capabilities.

## Editing, tools and scanning

`DocumentTools` is the only way in for the UI. It checks the source against its
fingerprint, refuses protected files and files over 64 MiB, runs the work in
isolates, has PDFium open the result, and only then adds it to the library as a
new document. The source file and its library entry are never written.

- `lib/domain/page_marks.dart` describes what a person adds, in points from the
  top-left of the page as shown. `PageDrawing` maps this to rotated and cropped
  pages.
- `pdf_editing.dart` and `pdf_protect.dart` write PDF bytes with `pdf_document`
  and `pdf_cos` (pure Dart). `TextShaper` shapes Arabic and orders mixed text,
  because PDF needs final glyphs. Only the glyphs used are embedded.
- **Blackouts** remove the content, rewrite the whole file so no older revision
  remains, and are then checked with PDFium: if any character is still under a
  box, the page is replaced by a picture. A blackout is never just a black box.
- **Text recognition** (`lib/services/ocr`) runs Tesseract's LSTM models in pure
  Dart. `assets/ocr` holds them without their word lists; rebuild them with
  `tool/build_ocr_models.py`. Recognized words are written as invisible text
  over the page picture.
- **Translation** (`text_translator.dart`) runs Mozilla's Marian models through
  `mariannmt_wrapper`, which does the work in its own isolate. `assets/translation`
  holds the models; `tool/build_translation_models.py` fetches them again. The
  engine reads files, so each model is unpacked into the cache folder on first
  use and its SHA-256 checked. Models are freed when the reader closes.
- **Scans** (`page_scan.dart`): corner detection needs a bright sheet with sharp
  edges and otherwise keeps the whole picture for the person to adjust.
- **Saved signatures** are in `signatures.json` in the data directory (12 at
  most). A damaged file is set aside and never blocks the library.

## Several PDFs from the system

A PDF opened from the system appears above any open reader; going back returns
to the earlier one. A reader reloads its notes and bookmarks when the one above
closes, because both can show the same document.

## Page-copy editing foundation

`PageCopy` selects/reorders/duplicates pages into
new PDF bytes using the existing pinned pdfrx/PDFium dependency. It never writes
the source or library index. The reader's macOS/Linux Save As workflow requires a new
output destination and discloses that document-level forms, signatures, outlines
and app-local sidecar annotations are not preserved by this operation. Text, form
and signature editing are separate, as described above.

Requests are snapshotted and bounded to 1,000 output pages. Inputs and encoded
outputs are limited to 64 MiB; encoding itself can transiently allocate more,
so this byte limit is not an operating-system memory cap. Encrypted or
assembly-restricted documents are rejected, not decrypted into unsecured output.
The original fingerprint is verified before and after copying; output is opened
again and its page count checked before return. Source/output handles are disposed
on failures. Native libraries and platform release gates are unchanged.
