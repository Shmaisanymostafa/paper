// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:mariannmt_wrapper/mariannmt_wrapper.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/translation_text.dart';

/// Translates between Arabic and English on this device, with Mozilla's models
/// from `assets/translation`. Nothing is sent or downloaded.
class TextTranslator {
  TextTranslator({Future<Directory> Function()? folder})
    : _folder = folder ?? getApplicationCacheDirectory;

  /// The engine reads models from files. They live in the cache folder because
  /// the app can always unpack them again.
  final Future<Directory> Function() _folder;

  /// Unpacked size and SHA-256 of each file, from docs/translation-models.json.
  /// The engine tells files apart by these endings and stops the app on others.
  static const files = <String, (int, String)>{
    'ar-en.model.bin': (
      31561787,
      '7b7af0282dc5f4d8805b9a298c2fa828967e3f09ca10f1942ebeea0b2cfc12fa',
    ),
    'ar-en.shortlist.bin': (
      4627200,
      '4b45f14dbea40d368093a13563fc1ca48457ee70c1291c82b206f3baff210081',
    ),
    'ar-en.vocabulary.spm': (
      860035,
      '51b4ee3f828d10015464523d0b4f5a6c086b0b2a9bde716a581001cf6c260366',
    ),
    'en-ar.model.bin': (
      31561787,
      'ae659d7045fc2e5d6ba50583586a5d94ee4358d92c019847e37b57a0e627faa8',
    ),
    'en-ar.shortlist.bin': (
      3139692,
      '2b7194817c5dd9225ca90c0d908cc92e1d6d1f45625781a5feb037ac568d6a61',
    ),
    'en-ar.vocabulary.spm': (
      863591,
      '8d93c54aa5e2044c416ec680b5ff9af0227bd698521666e8b1a1ea1b041fbae8',
    ),
  };

  static bool? _available;

  /// False where the engine is missing: 32-bit phones and Android before 9.
  bool get isAvailable => _available ??= _canLoad();

  static bool _canLoad() {
    try {
      if (Platform.isAndroid || Platform.isLinux) {
        DynamicLibrary.open('libmariannmt_wrapper.so');
      } else if (Platform.isWindows) {
        DynamicLibrary.open('mariannmt_wrapper.dll');
      } else {
        DynamicLibrary.open('mariannmt_wrapper.framework/mariannmt_wrapper');
      }
      return true;
    } on ArgumentError {
      return false;
    }
  }

  // One engine for the whole app, so its calls wait for each other.
  static Future<void> _queue = Future.value();
  static final _loaded = <TranslationDirection>{};

  static Future<T> _inOrder<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Translates each paragraph. The first use of a direction takes longer,
  /// because its model is unpacked and loaded.
  Future<List<String>> translate(
    List<String> paragraphs,
    TranslationDirection direction,
  ) => _inOrder(() async {
    if (!_loaded.contains(direction)) {
      final folder = await _unpack(direction);
      await MarianTranslator.loadModelAsync(
        engineConfig(folder.path, direction),
        direction.id,
      );
      _loaded.add(direction);
    }
    return MarianTranslator.translateMultipleAsync(paragraphs, direction.id);
  });

  /// Frees the memory the models use. The next translation loads them again.
  Future<void> release() => _inOrder(() async {
    if (_loaded.isEmpty) return;
    _loaded.clear();
    await MarianTranslator.cleanupAsync(false);
  });

  Future<Directory> _unpack(TranslationDirection direction) async {
    final folder = Directory(
      p.join((await _folder()).path, 'translation-models'),
    );
    await folder.create(recursive: true);
    for (final MapEntry(key: name, value: (size, hash)) in files.entries) {
      if (!name.startsWith(direction.id)) continue;
      final file = File(p.join(folder.path, name));
      // A finished file is only ever put in place whole and checked.
      if (await file.exists() && await file.length() == size) continue;
      final data = await rootBundle.load('assets/translation/$name.gzip');
      final packed = TransferableTypedData.fromList([
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      ]);
      final path = file.path;
      await Isolate.run(() => unpackModel(packed, path, hash));
    }
    return folder;
  }

  /// Writes the unpacked model to [path], unless it is not the reviewed file:
  /// the engine can stop the whole app when it reads a damaged one.
  static void unpackModel(
    TransferableTypedData packed,
    String path,
    String hash,
  ) {
    final data = gzip.decode(packed.materialize().asUint8List());
    if (sha256.convert(data).toString() != hash) {
      throw const FormatException('Damaged translation model.');
    }
    final part = File('$path.part')..writeAsBytesSync(data, flush: true);
    part.renameSync(path);
  }

  /// The settings Firefox uses for these models. Paths are quoted for YAML.
  static String engineConfig(String folder, TranslationDirection direction) {
    String path(String kind) =>
        "'${p.join(folder, '${direction.id}.$kind').replaceAll("'", "''")}'";
    return '''
models: [${path('model.bin')}]
vocabs: [${path('vocabulary.spm')}, ${path('vocabulary.spm')}]
shortlist: [${path('shortlist.bin')}, false]
beam-size: 1
normalize: 1.0
word-penalty: 0
max-length-break: 128
mini-batch-words: 1024
max-length-factor: 2.0
skip-cost: true
cpu-threads: 0
quiet: true
quiet-translation: true
gemm-precision: int8shiftAlphaAll
alignment: soft
''';
  }
}
