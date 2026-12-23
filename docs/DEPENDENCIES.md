# Dependency and licensing review

## Current release review — 2026-11-18

The lockfile was updated on 2026-12-21 for pdfrx 3.8.1, with Flutter 3.50.3 /
Dart 3.14.3. The inventory check verifies the actual package license texts, their
raw SHA-256 values and the lockfile hash. pdfrx still uses PDFium chromium/8125. The raw macOS arm64 PDFium
hook output matches the recorded `a45c4464…` binary hash; Flutter's packaged
copy can differ after Mach-O wrapping/signing and must be qualified separately.

On Windows/Linux the printing plugin and pdfrx both bundled a PDFium library
with the same file name into the same folder (printing defaulted to chromium/5200,
pdfrx uses chromium/8125). Since 2026-11-27 `windows/pdfium_pin.cmake` and
`linux/pdfium_pin.cmake` pin the printing plugin to chromium/8125 and the install
step fails unless the one bundled library matches the recorded SHA-256 for the
target, which covers both downloads. Hashes, notice comparison and the plugin
API check are in [native-pdfium-windows-linux.json](native-pdfium-windows-linux.json).
The pinned pdfium_dart 0.4.5 hook checks the SHA-256 of each archive it
downloads. Android has no install-time check yet and needs its own
exact-artifact advisory and notice review. A successful build alone
does not close that gate.

Use `python3 tool/license_inventory.py --check` for non-mutating verification.
Regenerate notices only after an intentional dependency update and review the
diff. See [current build/test evidence](RELEASE_READINESS.md) and the
[third-party notice index](../THIRD_PARTY_NOTICES.md).

## Component review

Reviewed 2026-11-12 from primary package/upstream sources. This is an engineering
inventory, not a claim that every resolved binary has been qualified.

| Selected component | License | Review and remaining requirement |
| --- | --- | --- |
| Cave Paper source | MIT | Full license at repository root |
| Flutter/Dart SDK | BSD-style plus engine notices | Not bundled here; verify exact chosen SDK notices |
| material_ui 1.14.0 | BSD-3-Clause | Official Flutter standalone Material; use its own localizations |
| pdfrx 3.8.1 | MIT | Viewer/search/outline API inspected; notice included |
| pdfium_flutter 0.4.4 / pdfium_dart 0.4.5 | MIT wrappers | pdfium_dart is used directly to write annotations. Its hook now checks each PDFium archive against a pinned SHA-256 |
| ffi 2.2.0 | BSD-3-Clause | Native memory for those calls |
| pdfrx_engine | MIT | Transitive engine selected by pdfrx; not manually overridden |
| PDFium native builds | BSD-style + third-party licenses | Exact artifacts/notices must be collected and inspected |
| file_selector 1.0.4 | BSD-3-Clause | Open on all five targets; Save As unavailable on Android/iOS |
| printing 5.15.1 / pdf 3.13.1 | Apache-2.0 | Explicit system print dialog; package license texts collected. Windows/Linux PDFium pinned to pdfrx's chromium/8125 and hash-checked at install (printing UI hidden there); Apple uses system PDF rendering. |
| share_plus 13.3.0 | BSD-3-Clause | Native user-initiated file sharing; source/license inspected, exact transitive notices collected; device acceptance pending |
| path_provider 2.1.5 | BSD-3-Clause | Native app support directory, no web target |
| crypto 3.0.8 / path 1.9.1 | BSD-3-Clause | Hashing and safe managed paths. crypto moved from 3.0.7 for pdf_cos |
| pdf_document / pdf_cos 16.6.0 | Apache-2.0 | Pure Dart; read and write PDF structure for editing, blackouts and AES-256. No network or native code used. Pinned exactly |
| bidi 2.0.13 | MIT | Pure Dart; orders mixed Arabic and English text |
| image 4.13.1 | MIT | Pure Dart; decodes and encodes JPEG/PNG |
| image_picker 1.2.4 | BSD-3-Clause / Apache-2.0 | System camera and photo picker on Android/iOS; device acceptance pending |
| Tesseract tessdata_fast `ara`, `eng` | Apache-2.0 | Data only, word lists removed by `tool/build_ocr_models.py`, which checks the source SHA-256. Tesseract's own code is not included |
| mariannmt_wrapper 1.0.4 | MPL-2.0 | Translation engine: builds bergamot-translator, Marian and CLD2 from source in the package. Pinned exactly; no network code is used. New package with few users. On Android it is built for arm64-v8a and x86_64 only and asks for API 28; the app overrides that in its manifest and hides Translate where the engine does not load |
| Mozilla `ar-en`, `en-ar` models | MPL-2.0 | Data only, unmodified. `tool/build_translation_models.py` fetches them again and checks them against `docs/translation-models.json` |
| IBM Plex Sans / Sans Arabic | SIL OFL 1.1 | Four unmodified TTF files and both license notices included |

## Version and offline findings

The selected pdfrx release requires Flutter >=3.50/Dart >=3.14. Version 2.12.0
swapped the copy and print permission bits, so copying a protected PDF could be
allowed; 3.4.2 and later fix this and `test/pdf_permissions_native_test.dart`
guards it. The PDFium build, chromium/8125, did not change in the upgrade. The
source of 2.12.0 was inspected at `b500740c3952af87502aa33dbc0bba900783f397`;
3.8.1 has not had the same full source review. It uses the
`material_ui` family, so this application uses that consistently, including its
localization delegates. No Syncfusion or proprietary/commercial-license PDF SDK
has been selected.

The inspected pdfium_dart hook downloads non-V8 PDFium from the third-party
`bblanchon/pdfium-binaries` project, with a pinned Chromium release in the hook.
It extracts the library member, **not all of the archive's notices**. Therefore
Flutter's Dart package license screen alone is insufficient. Apple uses the
wrapper's XCFramework packaging; it must be audited independently. Preserve the
exact package lock, archive URLs, SHA256s, build hooks, native binary versions and
all license texts for each target, and check native vulnerabilities before use.

Mac continuation resolved 93 packages and committed their lockfile and license inventory.
The hook's mac-arm64 PDFium archive and native binary were verified; provenance is in
`native-pdfium-macos-arm64.json`, full notices in `assets/notices/`. The Apple
XCFramework used by native platform builds still requires a separate audit.
No native binary is distributed in this repository. Do not publish installers until
platform-native license and security qualification is complete.

## Complete the audit

1. Run `flutter pub get` in an authorized environment. Review and commit the
   resulting `pubspec.lock`; do not fabricate a lock or use floating git refs.
2. Run `python3 tool/license_inventory.py`. It collects actual LICENSE files
   from the resolved package configuration and hashes the lockfile. Missing
   texts fail. Manually classify every package and plugin, including platform,
   build-time and native dependencies; collecting a license is not compatibility
   approval.
3. Inspect the exact downloaded PDFium archives and include their full notice
   sets in `assets/notices/native/`, adding that directory to pubspec assets and
   the in-app license view. Preserve the archive hashes and provenance report.
4. Verify the MIT/BSD/Apache/OFL or other discovered obligations are satisfied.
   Stop on unknown/proprietary or incompatible terms; select another engine if
   necessary rather than claiming the release is fully open source.
5. Bundle the notices in each installer and test the license screen offline.

## Primary sources

- https://pub.dev/packages/pdfrx/versions/2.12.0
- https://github.com/espresso3389/pdfrx/blob/b500740c3952af87502aa33dbc0bba900783f397/packages/pdfrx/pubspec.yaml
- https://github.com/espresso3389/pdfrx/blob/b500740c3952af87502aa33dbc0bba900783f397/packages/pdfium_dart/hook/build.dart
- https://github.com/bblanchon/pdfium-binaries
- https://pdfium.googlesource.com/pdfium/+/refs/heads/main/LICENSE
- https://pub.dev/packages/material_ui/versions/1.0.0/license
- https://pub.dev/packages/file_selector/versions/1.0.4
- https://pub.dev/packages/path_provider/versions/2.1.5/license
- https://pub.dev/packages/crypto/versions/3.0.7/license
- https://github.com/IBM/plex

## Apple archive inspection (2026-11-13)

The exact 24,313,448-byte XCFramework archive was downloaded without execution.
Its SHA256 matches both the installed SPM/podspec pin and GitHub release metadata.
The archive includes macOS arm64/x86_64, iOS arm64, simulator and Catalyst slices.
None of its 136 ZIP entries is a LICENSE, NOTICE or COPYING file. Therefore the
wrapper MIT notice alone does not establish native redistribution compliance.
The existing Chromium 8125 notices must be reconciled with this Apple build's
upstream provenance and bundled before installer publication. This is an
identified documentation gap, not a finding of incompatible licensing.
See `native-pdfium-apple.json`. The downloaded ZIP is ignored by Git; no binary
was executed, installed or committed, and no native build was started.

### Apple notice reconciliation completed

The release-tagged `espresso3389/pdfium-xcframework` build.sh repackages seven
non-V8 Chromium 8125 upstream archives (two macOS, five iOS/Catalyst/simulator).
All seven were verified against GitHub release asset SHA256 digests. Their 19
license files are byte-identical across architectures and match all 19 original
notices already bundled under `assets/notices/native-macos-arm64/`. The combined
notice is already registered in the offline license UI. See
`apple-upstream-notices.json` for each archive URL, size, digest and notice hash.
A regression test verifies this inventory against the bundled texts.

This closes the missing upstream-notice collection/reconciliation gap for Apple
source packaging. Final installed-app notice rendering, binary build provenance
and vulnerability review remain separate release gates; no native runtime test
or blanket legal/security clearance is implied. No downloaded code was run.
