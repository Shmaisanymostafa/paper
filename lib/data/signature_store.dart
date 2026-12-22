// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../domain/library.dart';
import '../domain/page_marks.dart';

/// Signatures kept for reuse, in one file inside the library folder. They
/// stay on this device and are only copied into a PDF when placed on a page.
class SignatureStore {
  SignatureStore(this.root);
  final Directory root;

  static const maxSignatures = 12;

  File get _file => File(p.join(root.path, 'signatures.json'));

  /// Saved signatures, newest first. An unreadable file counts as empty and
  /// is set aside, never deleted.
  Future<List<Signature>> load() async {
    final file = _file;
    if (!await file.exists()) return [];
    try {
      if (await file.length() > 48 * 1024 * 1024) {
        throw const FormatException('Too large');
      }
      final json = jsonDecode(await file.readAsString());
      if (json is! Map<String, dynamic> || json['version'] != 1) {
        throw const FormatException('Unknown version');
      }
      return [
        for (final item in json['signatures'] as List<dynamic>)
          _decode(item as Map<String, dynamic>),
      ];
    } on FileSystemException {
      rethrow;
    } on Object {
      await file.rename(
        '${file.path}.damaged-${DateTime.now().microsecondsSinceEpoch}',
      );
      return [];
    }
  }

  Future<List<Signature>> add(Signature signature) async {
    final current = await load();
    if (current.length >= maxSignatures) {
      throw const LibraryFormatException('Too many signatures.');
    }
    return _write([signature, ...current.where((s) => s.id != signature.id)]);
  }

  Future<List<Signature>> remove(String id) async =>
      _write([...(await load()).where((s) => s.id != id)]);

  Future<List<Signature>> _write(List<Signature> signatures) async {
    await root.create(recursive: true);
    final temp = File('${_file.path}.${newId()}.tmp');
    try {
      await temp.writeAsString(
        jsonEncode({
          'version': 1,
          'signatures': [for (final s in signatures) _encode(s)],
        }),
        flush: true,
      );
      await temp.rename(_file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
    return signatures;
  }

  static String newId() {
    final random = Random.secure();
    return [for (var i = 0; i < 16; i++) random.nextInt(36).toRadixString(36)]
        .join();
  }

  static Map<String, Object?> _encode(Signature s) => {
    'id': s.id,
    'aspectRatio': s.aspectRatio,
    'color': s.color,
    'weight': s.weight,
    if (s.image case final image?)
      'image': base64Encode(image)
    else
      'strokes': s.strokes,
  };

  static Signature _decode(Map<String, dynamic> json) => Signature(
    id: json['id'] as String,
    aspectRatio: (json['aspectRatio'] as num).toDouble(),
    color: json['color'] as int,
    weight: (json['weight'] as num).toDouble(),
    image: json['image'] == null ? null : base64Decode(json['image'] as String),
    strokes: [
      for (final stroke in (json['strokes'] as List<dynamic>?) ?? const [])
        [for (final v in stroke as List<dynamic>) (v as num).toDouble()],
    ],
  );
}
