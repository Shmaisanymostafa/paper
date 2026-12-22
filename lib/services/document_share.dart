// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;

import '../data/library_repository.dart';
import '../domain/library.dart';

/// Explicit export only: never decrypts or changes the library's PDF. Notes are
/// sent as a separate file, or, when the caller passes [share]'s `pdfBytes`, as
/// a new PDF copy that already has them written in.
class DocumentShare {
  DocumentShare({
    Future<ShareResult> Function(ShareParams)? share,
    Future<Directory> Function()? temporaryDirectory,
  }) : _share = share ?? SharePlus.instance.share,
       _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory;

  final Future<ShareResult> Function(ShareParams) _share;
  final Future<Directory> Function() _temporaryDirectory;
  bool _busy = false;

  static const _prefix = 'cave-paper-share-';

  /// Long enough for a slow recipient to finish reading a shared file.
  static const staleAfter = Duration(hours: 24);

  /// Best effort: deletes only this app's own share folders, never fails a
  /// share or startup, and leaves recent copies for recipients still reading.
  Future<void> removeStaleCopies({DateTime? now}) async {
    final cutoff = (now ?? DateTime.now()).subtract(staleAfter);
    try {
      final cache = await _temporaryDirectory();
      if (!await cache.exists()) return;
      await for (final entry in cache.list(followLinks: false)) {
        if (entry is! Directory ||
            !p.basename(entry.path).startsWith(_prefix)) {
          continue;
        }
        try {
          if ((await entry.stat()).modified.isBefore(cutoff)) {
            await entry.delete(recursive: true);
          }
        } on FileSystemException {
          continue;
        }
      }
    } catch (_) {
      // The cache may be unavailable; the next start or share tries again.
    }
  }

  static bool get supported =>
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.isMacOS ||
      Platform.isWindows;

  Future<void> share({
    required LibraryRepository repository,
    required PaperDocument document,
    required Rect origin,
    required bool includeAnnotations,
    Uint8List? pdfBytes,
    bool Function()? isActive,
  }) async {
    if (_busy) return;
    _busy = true;
    Directory? stagedDirectory;
    var handedOff = false;
    try {
      await removeStaleCopies();
      // Verify the imported copy still exists and belongs to this fingerprint.
      await repository.verifyDocument(document);
      if (isActive != null && !isActive()) return;
      final file = repository.documentFile(document.id);
      final title = safeName(document.title);
      final cache = await _temporaryDirectory();
      // Native providers may return an app-specific path that does not exist yet.
      await cache.create(recursive: true);
      final directory = await cache.createTemp(_prefix);
      stagedDirectory = directory;
      // Path-backed files ignore name overrides on some native platforms.
      // Bound the copy even if the source grows after verification, then verify
      // the staged bytes: the managed file may have changed during preparation.
      final copy = File(p.join(directory.path, '$title.pdf'));
      if (pdfBytes != null) {
        // A copy derived from the verified original, with notes written in.
        await copy.writeAsBytes(pdfBytes, flush: true);
      } else {
        await file.openRead(0, document.byteLength + 1).pipe(copy.openWrite());
      }
      if (await copy.length() != (pdfBytes?.length ?? document.byteLength) ||
          (pdfBytes == null &&
              (await sha256.bind(copy.openRead()).first).toString() !=
                  document.id)) {
        throw const LibraryFormatException(
          'PDF copy is missing or changed. Import your original again.',
        );
      }
      if (isActive != null && !isActive()) return;
      final files = <XFile>[XFile(copy.path, mimeType: 'application/pdf')];
      final names = <String>['$title.pdf'];
      if (includeAnnotations) {
        files.add(
          XFile.fromData(
            utf8.encode(
              AnnotationBundle(
                documentId: document.id,
                notes: document.notes,
                bookmarks: document.bookmarks,
              ).encode(),
            ),
            mimeType: 'application/json',
          ),
        );
        names.add('$title.paper.json');
      }
      if (isActive != null && !isActive()) return;
      // Keep cached copies after handing off: receivers may read asynchronously.
      // A native share result is not proof of delivery. Do not claim success.
      handedOff = true;
      await _share(
        ShareParams(
          files: files,
          fileNameOverrides: names,
          sharePositionOrigin: origin,
        ),
      );
    } finally {
      _busy = false;
      if (!handedOff && stagedDirectory != null) {
        try {
          await stagedDirectory.delete(recursive: true);
        } on FileSystemException {
          // Best effort: never hide the preparation failure with cleanup errors.
        }
      }
    }
  }

  /// Shares picture files made from a PDF's pages.
  Future<void> sharePictures({
    required Stream<Uint8List> pictures,
    required String Function(int index) name,
    required String mimeType,
    required Rect origin,
  }) async {
    if (_busy) return;
    _busy = true;
    Directory? staged;
    var handedOff = false;
    try {
      await removeStaleCopies();
      final cache = await _temporaryDirectory();
      await cache.create(recursive: true);
      final directory = staged = await cache.createTemp(_prefix);
      final files = <XFile>[], names = <String>[];
      await for (final bytes in pictures) {
        final file = File(p.join(directory.path, name(files.length)));
        await file.writeAsBytes(bytes, flush: true);
        names.add(p.basename(file.path));
        files.add(XFile(file.path, mimeType: mimeType));
      }
      if (files.isEmpty) return;
      handedOff = true;
      await _share(
        ShareParams(
          files: files,
          fileNameOverrides: names,
          sharePositionOrigin: origin,
        ),
      );
    } finally {
      _busy = false;
      if (!handedOff && staged != null) {
        try {
          await staged.delete(recursive: true);
        } on FileSystemException {
          // Best effort, as above.
        }
      }
    }
  }

  static String safeName(String title) {
    var name = title
        .replaceAll(RegExp(r'[\x00-\x1f\x7f/\\:*?"<>|]'), '_')
        .trim();
    name = name.replaceAll(RegExp(r'^\.+|\.+$'), '');
    if (name.toLowerCase().endsWith('.pdf')) {
      name = name.substring(0, name.length - 4);
    }
    if (name.isEmpty) name = 'document';
    if (RegExp(
      r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)',
      caseSensitive: false,
    ).hasMatch(name)) {
      name = '_$name';
    }
    // 60 runes use at most 240 UTF-8 bytes, leaving room for .paper.json.
    return String.fromCharCodes(name.runes.take(60));
  }
}
