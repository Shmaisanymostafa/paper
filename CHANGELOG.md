# Changelog

Changes are recorded here before release. No binary version has been qualified
by this repository review. `0.1.0-beta.5+5` is the current candidate version in
`pubspec.yaml`, not a claim of an accepted installer.

## Unreleased

### Line focus — 2026-12-24

- **Line focus** (reader menu, and it can be pinned to the toolbar) dims the
  page and leaves only the line you are reading clear. Tap low on the page for
  the next line and high for the previous one, or use the up and down arrow keys.
  The page scrolls by itself, and scrolling freely moves the clear line too.
- It follows columns, from right to left on Arabic pages, and finds lines on
  scanned pages, also when they are a little crooked. Where there are no lines,
  such as on a photo, drag a plain band.
- Choose how dark the rest gets, separately for dark pages, and keep one or
  three lines clear. Leave with the close button, Back or Escape.
- While it is on, a tap in the middle of a phone screen shows or hides the bars,
  and links do not open.

### Scrolling and full view reading — 2026-12-23

- **Fast swipes keep going** on Android and iOS. A hard swipe used to stop after
  about a page; it now passes many. A touch stops the page.
- **The bars hide while you scroll** on Android and iOS, and a tap on the page
  hides or shows them. They slide over the page, so the text stays in place.
  They stay visible while you draw, beside an open side panel, and when a screen
  reader is on. Desktop is unchanged.
- **A page handle** appears at the side of long PDFs while they scroll. Drag it
  to move through the whole document.
- **Links are no longer tinted.** Turn on "Highlight links" in Page display to
  see them. They open when tapped either way.

### Signing, editing, PDF tools and scanning — 2026-12-22

Everything below works offline and saves a **new** document. The original PDF
never changes. Password-protected PDFs and files over 64 MiB are refused.

- **Edit and sign** (reader and library menus): put your signature, text or a
  picture on any page, move and resize it, or repeat it on every page. A
  signature is drawn, or taken from a photo of one on paper, and can be kept on
  this device for next time. It is a picture of a signature, not a
  certificate-based digital signature.
- **Change text**: tap a line and type its replacement, in English or Arabic.
  Text drawn in unusual ways cannot be changed, and long lines do not reflow.
- **Fill in forms**: text, tick boxes, choices and lists. The form stays
  editable. Scripts and calculations in a form do not run.
- **Black out**: removes the text, pictures and drawing underneath, plus the
  file's attachments, scripts and hidden details. A page that cannot be taken
  apart safely becomes a picture.
- **PDF tools**: page numbers (Western or Arabic digits), text watermark,
  password (AES-256), smaller file, pages saved as JPEG or PNG, and **Read
  scanned text**.
- **Scan or add pictures**: makes a PDF from the camera (Android and iOS) or
  from picture files. Finds the paper, straightens it, cleans it up, and can
  read its text.
- **Text recognition in Arabic and English** runs on the device with bundled
  models. It makes mistakes, mostly on poor photos, tables and decorative text.
- The sample PDF now has a form you can fill in.

### One codebase: December fixes on the release branch — 2026-12-22

- A PDF opened from the system now appears at once, even while another is open.
- Save As for pages, highlighted copies and annotation JSON works when only the
  chosen file is writable, as in the macOS sandbox. It still never replaces an
  existing file.
- **Page display** replaces the separate night and two-page switches: dark pages,
  and pairs left to right or right to left, on every screen size. Earlier choices
  carry over. The first page now stands alone as a cover.
- **Save copy with highlights** asks first and, on macOS/Linux, can also save to a
  new file outside the library.
- PDFs that forbid copying are respected even when they allow printing. Fixed by
  pdfrx 3.8.1, which needs Flutter 3.50.
- Chosen PDFs can be added from a folder on macOS, Windows and Linux.
- Library search ignores Arabic letter variants, vowel marks and tatweel.
- A first start follows the device language (English or Arabic).
- Notes are listed by page.
- The reading position is saved apart from the recovery snapshots.
- Old shared PDF copies are deleted from the cache after 24 hours.
- Android opts out of cloud backup.
- GitHub Actions also builds for the iOS simulator and tests with the real PDFium.

### Release preparation — 2026-11-27

- **Windows/Linux PDFium fix:** pdfrx and the printing plugin both bundled a
  PDFium library under the same file name, from different releases (8125 and
  5200), so one silently replaced the other. The runners now pin the printing
  plugin to pdfrx's chromium/8125 and the install step fails unless the bundled
  library matches the recorded SHA-256 (`windows/pdfium_pin.cmake`,
  `linux/pdfium_pin.cmake`, `docs/native-pdfium-windows-linux.json`).
- **Google Play build:** `CAVE_STORE_BUILD=1` leaves All files access out of the
  release manifest; the device list then reports itself unavailable. Default
  builds are unchanged.
- **About** shows the real version from one constant, checked against
  `pubspec.yaml` by a test.
- **GitHub Actions** runs `tool/check.py` and unsigned Linux, Windows, macOS
  and Android debug builds on pull requests and `main`.
- README rewritten as a short product page; detailed scope and limits moved to
  `docs/DEVELOPMENT.md`. Store listing text (English/Arabic) added under
  `fastlane/metadata/android`.

### Pen, colours, highlights inside PDFs and default-app check — 2026-11-26

- **Draw with pen** (reader menu): one finger draws, two fingers zoom; six
  colours, undo last stroke, Done. Drawings are notes like highlights (listed,
  captioned, removed, exported in annotation JSON) and are written as standard
  ink annotations by "Save copy with highlights".
- **Highlight colour** (reader menu): new highlights use the chosen colour; both
  colours are remembered. Notes and drawings show their colour in the list.
- **In this PDF**: the notes panel lists highlights, text marks, comments and
  drawings already stored inside the file (by other apps or by Cave Paper's own
  saved copies), with the marked text, and jumps to their page. Read-only;
  bounded to 500 pages and 2,000 items.
- Comments inside PDFs no longer get pdfrx's blue "link" tint; only real links
  (web addresses and jumps) are tinted.
- **Default PDF app (Android)**: the help now says which app opens PDFs right
  now (and therefore whose icon file managers show) and links to that app's
  App info page to clear it. It never changes the default itself.

### Highlights saved into the PDF — 2026-11-26

- **Save copy with highlights** (reader menu) and **PDF with highlights** (share
  dialog) write Cave Paper's highlights and notes into a new copy of the PDF as
  standard annotations, so other PDF apps show them: a highlight per passage,
  with the note as its comment, and a sticky note for each page note. Written
  through PDFium's own annotation functions (`pdfium_dart`, already shipped with
  pdfrx, now a direct dependency together with `ffi`).
- The copy is saved incrementally: the original bytes come first, unchanged, so
  forms, outlines, links and existing annotations are kept. The library's
  original file and its notes never change. Encrypted PDFs and PDFs that do not
  allow annotation changes are refused.
- Verified against real PDFium in tests and rendered by Apple PDFKit by hand.

### Page editing, favourites and reading modes — 2026-11-26

- **Edit pages** (library menu and reader menu, all platforms): drag to reorder,
  rotate, delete, keep only selected pages, reverse, and add pages from other
  library PDFs or a chosen file (merge), with undo and a discard warning. Saving
  creates a new library document; the originals stay byte-for-byte unchanged.
  Protected PDFs are refused. Forms, signatures, outlines and app notes are not
  carried over.
- **Favourites**: mark documents from their menu and filter the library.
- **Reading progress**: the page count is learned when a PDF is opened and the
  library shows "Page X of Y" with a progress bar.
- **Night pages**: inverted page colours with hue correction (display only).
- **Two-page view** on wide screens, right-to-left pairs in Arabic.
- On this device: sort reads "Date modified", quick filters for the busiest
  folders (Download, WhatsApp, …).
- Phones: the library heading is left out (the app bar shows the name) and the
  Allow access button sits above the explanation, so it is visible without
  scrolling.
- Library metadata gains optional `favorite` and `pageCount`, settings gain
  `nightPages` and `twoPages`; older libraries load unchanged.

### Device library, sharing and Cave theme — 2026-11-25

- **On this device** (opt-in): lists PDFs already on the device without
  copying them; a PDF is copied into the library only when opened. Android
  searches shared storage after the person grants All files access (read-only
  legacy permission up to Android 10). Windows/Linux search Desktop, Documents
  and Downloads; macOS and desktop can add folders through the system picker.
  iOS does not offer it. The scan never follows links and skips hidden folders
  and other apps' private Android data.
- **Share to Cave Paper** on Android (single and multiple PDFs).
- Files opened from another Android app keep their real name as the library
  title instead of a temporary `paper-import-…` name.
- First-page thumbnails and a "Continue reading" row in the library.
- Ctrl+O / Cmd+O opens a PDF from the library.
- **Default PDF app** help in Settings: per-platform steps, and on Windows a
  button that opens Default apps. The app still never changes defaults itself.
- Cave design-system colours, a new **Black** appearance and 10px rectangular
  buttons.

### Android installation fix — 2026-11-19

- Refuse ordinary unsigned release builds when local signing is missing;
  allow unsigned artifacts only through explicit audit opt-in.
- Document APK signature verification and preserve existing app data when
  diagnosing update/signing conflicts. A local development-signed test copy
  fixes the confirmed unsigned-artifact installation blocker.

### Release-readiness fixes — 2026-11-18

- Publish annotation JSON as a new file without replacing existing files,
  symlinks or hardlinks on macOS/Linux; use explicit clipboard export on
  Windows/mobile until safe native publication is qualified there.
- Bound and fingerprint-check staged shared PDFs before native handoff;
  abort and clean preparation files if the source changes or disappears.
- Release late native access grants after screen disposal and recover from
  bridge errors; guard disposed picker/dialog/viewer callbacks.
- Remove Android debug signing from release builds; support validated local
  signing configuration and explicitly unsigned unconfigured release output.
- Disable Xcode's injected debugger entitlement in macOS Release builds;
  retain development configuration and sandbox permissions.
- Correct native app/company metadata; add author/SPDX attribution,
  contributor/conduct/support guidance and a third-party notice index.
- Correct setup instructions and release gates; discover all tooling tests and
  verify lockfile/package notice consistency in the check command.

### Implemented candidate features

- Offline managed PDF import/read/search/outline, bookmarks and reading state.
- Fingerprinted local notes/highlights, edit/removal Undo and annotation JSON.
- English/Arabic RTL, bundled IBM Plex and system/light/dark appearance.
- Checksummed metadata generations, serialized updates and corruption recovery.
- Grouped/pinnable tools, focus mode, remembered panels and library search/sort.
- Keyboard Find, accessible page navigation and lazy original-page thumbnails.
- First-import guidance; device-wide access only through the opt-in device list.
- User-initiated unchanged-PDF sharing with optional separate annotation JSON.
- System printing on Apple/Android with explicit limits and confirmation;
  Windows/Linux backend qualification remains blocked.
- Original-preserving page-copy/reorder/duplication/rotation to a new PDF on
  macOS/Linux, with explicit fidelity-loss warnings.
- Native PDF-opening adapter/association source for five targets; device and
  installation acceptance remain separate gates.
- Opt-in device PDF listing (see above); folder syncing is not offered.

See [release readiness](docs/RELEASE_READINESS.md) for current checks and
[validation history](docs/VALIDATION.md) for earlier scoped evidence.
