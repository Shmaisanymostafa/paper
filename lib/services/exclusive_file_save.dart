// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../domain/library.dart';

typedef _LinkNative = Int32 Function(Pointer<Uint8>, Pointer<Uint8>);
typedef _MallocNative = Pointer<Void> Function(UintPtr);
typedef _FreeNative = Void Function(Pointer<Void>);

/// POSIX no-replace publication: writes a private staged file completely before
/// atomically linking it to the chosen name. The destination is never opened for
/// writing, including when another process creates or replaces it concurrently.
///
/// The macOS sandbox grants access to the chosen file only, not its folder, so
/// staging beside it can be refused. The chosen name is then created exclusively
/// and written directly. That still never replaces an existing file or link, but
/// it is not atomic: other apps can see the file while it is being written.
class ExclusiveFileSave {
  static bool get supported => Platform.isMacOS || Platform.isLinux;

  static Future<void> save({
    required String path,
    required Uint8List bytes,
    required Directory libraryRoot,
    required String extension,
    // Deterministic race/failure test seam, not used by the app UI.
    Future<void> Function()? beforePublish,
    // Test seam for a folder the sandbox does not let the app write to.
    Future<Directory> Function(Directory parent)? createStaging,
  }) async {
    if (!supported ||
        bytes.isEmpty ||
        path.contains('\u0000') ||
        !p.isAbsolute(path) ||
        !['.pdf', '.json'].contains(extension) ||
        !path.toLowerCase().endsWith(extension)) {
      throw LibraryFormatException('Choose a new $extension filename.');
    }
    final parent = await Directory(p.dirname(path)).resolveSymbolicLinks();
    final root = await libraryRoot.resolveSymbolicLinks();
    final destination = p.join(parent, p.basename(path));
    if (p.equals(root, parent) || p.isWithin(root, destination)) {
      throw const LibraryFormatException(
        'Choose a location outside the library.',
      );
    }
    final Directory staging;
    try {
      staging = await (createStaging ?? _createStaging)(Directory(parent));
    } on FileSystemException catch (error) {
      if (!_accessDenied(error)) rethrow;
      await beforePublish?.call();
      await _createExclusively(destination, bytes);
      return;
    }
    try {
      final staged = File(p.join(staging.path, 'copy$extension'));
      await staged.writeAsBytes(bytes, flush: true);
      await beforePublish?.call();
      _linkNoReplace(staged.path, destination);
    } finally {
      // Never remove a user-selected destination, including after failures.
      // A cleanup failure can leave only our private staging copy behind.
      try {
        await staging.delete(recursive: true);
      } on FileSystemException {
        /* Keep evidence; publication outcome is unchanged. */
      }
    }
  }

  static Future<Directory> _createStaging(Directory parent) =>
      parent.createTemp('.paper-copy-');

  // EPERM is how the macOS sandbox refuses; EACCES is ordinary permissions.
  static bool _accessDenied(FileSystemException error) =>
      const [1, 13].contains(error.osError?.errorCode);

  static Future<void> _createExclusively(String path, Uint8List bytes) async {
    // O_EXCL: fails if any file or link, even a dangling one, has this name.
    final file = await File(path).create(exclusive: true);
    try {
      await file.writeAsBytes(bytes, flush: true);
    } catch (_) {
      // This call created the file, so an incomplete copy is ours to remove.
      try {
        await file.delete();
      } on FileSystemException {
        /* The original write failure is the useful error. */
      }
      rethrow;
    }
  }

  static void _linkNoReplace(String source, String target) {
    final native = DynamicLibrary.process();
    final malloc = native
        .lookupFunction<_MallocNative, Pointer<Void> Function(int)>('malloc');
    final free = native
        .lookupFunction<_FreeNative, void Function(Pointer<Void>)>('free');
    final link = native
        .lookupFunction<
          _LinkNative,
          int Function(Pointer<Uint8>, Pointer<Uint8>)
        >('link');
    Pointer<Uint8> string(String value) {
      final data = utf8.encode(value);
      final memory = malloc(data.length + 1).cast<Uint8>();
      if (memory == nullptr) throw StateError('Native allocation failed.');
      memory.asTypedList(data.length + 1).setAll(0, [...data, 0]);
      return memory;
    }

    final from = string(source);
    try {
      final to = string(target);
      try {
        if (link(from, to) != 0) {
          throw FileSystemException(
            'Cannot publish a new file without replacing an existing path.',
            target,
          );
        }
      } finally {
        free(to.cast());
      }
    } finally {
      free(from.cast());
    }
  }
}
