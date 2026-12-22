// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pdf_cos/pdf_cos.dart';

import '../domain/library.dart';

/// Rewrites a PDF so it only opens with [password], using AES-256 (PDF 2.0
/// security handler, revision 6). Every string and stream is encrypted; the
/// original bytes are not carried over.
Uint8List protectPdf(Uint8List bytes, String password, {Random? random}) {
  final key = utf8.encode(password);
  if (key.isEmpty || key.length > 127) {
    throw const LibraryFormatException('Invalid password.');
  }
  final CosDocument source;
  try {
    source = CosDocument.open(bytes);
  } on Object {
    throw const LibraryFormatException('This PDF cannot be protected.');
  }
  if (source.isEncrypted) {
    throw const LibraryFormatException('This PDF is already protected.');
  }
  final rng = random ?? Random.secure();
  Uint8List noise(int length) =>
      Uint8List.fromList([for (var i = 0; i < length; i++) rng.nextInt(256)]);

  final fileKey = noise(32);
  final cipher = Aes(fileKey);
  final copy = _EncryptedCopy(
    source,
    (data) => cipher.encryptContentPayload(data, noise(16)),
  );
  final root = source.trailer['Root'];
  if (root is! CosReference) {
    throw const LibraryFormatException('This PDF cannot be protected.');
  }
  final newRoot = copy.value(root);
  final info = source.trailer['Info'];
  final newInfo = info is CosReference ? copy.value(info) : null;

  // The password unlocks the random file key; these are the values a reader
  // checks it against (ISO 32000-2, 7.6.4.4).
  final userSalts = noise(16), ownerSalts = noise(16);
  Uint8List join(List<List<int>> parts) =>
      Uint8List.fromList([for (final p in parts) ...p]);
  final u = join([_hash(key, userSalts.sublist(0, 8), const []), userSalts]);
  final o = join([_hash(key, ownerSalts.sublist(0, 8), u), ownerSalts]);
  final none = Uint8List(16);
  final ue = Aes(_hash(key, userSalts.sublist(8), const []))
      .cbcEncrypt(none, fileKey);
  final oe = Aes(_hash(key, ownerSalts.sublist(8), u))
      .cbcEncrypt(none, fileKey);
  const permissions = -4; // everything allowed once opened
  final perms = Uint8List(16)
    ..setAll(0, [0xFC, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
    ..setAll(8, 'Tadb'.codeUnits)
    ..setAll(12, noise(4));
  CosString raw(Uint8List data) => CosString(data, isHex: true);
  const aes = CosName('AESV3'), standard = CosName('StdCF');
  final encrypt = CosDictionary({
    'Filter': const CosName('Standard'),
    'V': const CosInteger(5),
    'R': const CosInteger(6),
    'Length': const CosInteger(256),
    'P': const CosInteger(permissions),
    'U': raw(u),
    'O': raw(o),
    'UE': raw(ue),
    'OE': raw(oe),
    // One block with no chaining is CBC with an empty start value.
    'Perms': raw(cipher.cbcEncrypt(none, perms)),
    'CF': CosDictionary({
      'StdCF': CosDictionary({
        'CFM': aes,
        'AuthEvent': const CosName('DocOpen'),
        'Length': const CosInteger(32),
      }),
    }),
    'StmF': standard,
    'StrF': standard,
  });

  final out = BytesBuilder(copy: false)
    ..add(latin1.encode('%PDF-2.0\n'))
    ..add(const [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]);
  final serializer = CosSerializer(out, preserveRealPrecision: true);
  final offsets = <int, int>{};
  final objects = [...copy.objects, encrypt];
  for (var i = 0; i < objects.length; i++) {
    offsets[i + 1] = out.length;
    serializer.writeIndirectObject(CosIndirectObject(i + 1, 0, objects[i]));
  }
  final start = out.length;
  final id = raw(noise(16));
  CosXrefTableWriter(out)
    ..writeTable(offsets, (_) => 0, includeFreeHead: true)
    ..writeTrailer(
      CosDictionary({
        'Size': CosInteger(objects.length + 1),
        'Root': newRoot,
        'Info': ?newInfo,
        'Encrypt': CosReference(objects.length, 0),
        'ID': CosArray([id, id]),
      }),
    )
    ..writeEpilogue(start);
  return out.takeBytes();
}

/// Algorithm 2.B of ISO 32000-2: the slow password hash of revision 6.
Uint8List _hash(List<int> password, List<int> salt, List<int> extra) {
  var k = sha256.convert([...password, ...salt, ...extra]).bytes;
  var last = 0;
  for (var round = 0; round < 64 || last > round - 32; round++) {
    final part = [...password, ...k, ...extra];
    final block = Uint8List(part.length * 64);
    for (var i = 0; i < 64; i++) {
      block.setAll(i * part.length, part);
    }
    final e = Aes(k.sublist(0, 16)).cbcEncrypt(k.sublist(16, 32), block);
    last = e.last;
    final rest = e.take(16).fold(0, (sum, b) => sum + b) % 3;
    k = switch (rest) {
      0 => sha256,
      1 => sha384,
      _ => sha512,
    }.convert(e).bytes;
  }
  return Uint8List.fromList(k.sublist(0, 32));
}

/// Copies every object reachable from a document's roots, encrypting strings
/// and streams on the way.
class _EncryptedCopy {
  _EncryptedCopy(this.source, this.encrypt);
  final CosDocument source;
  final Uint8List Function(Uint8List) encrypt;
  final objects = <CosObject>[];
  final _done = <CosReference, CosObject>{};

  CosReference _add(CosObject object) {
    objects.add(object);
    return CosReference(objects.length, 0);
  }

  CosObject value(CosObject item) {
    switch (item) {
      case CosReference():
        if (_done[item] case final known?) return known;
        final target = source.resolve(item);
        switch (target) {
          case CosStream():
            return _stream(target, item);
          case CosDictionary():
            final copy = CosDictionary();
            _done[item] = _add(copy);
            _fill(copy, target);
          case CosArray():
            final copy = CosArray([]);
            _done[item] = _add(copy);
            copy.items.addAll(target.items.map(value));
          case CosNull():
            _done[item] = CosNull.instance;
          default:
            _done[item] = value(target);
        }
        return _done[item]!;
      case CosStream():
        return _stream(item, null);
      case CosDictionary():
        final copy = CosDictionary();
        _fill(copy, item);
        return copy;
      case CosArray():
        return CosArray(item.items.map(value).toList());
      case CosString():
        return CosString(encrypt(item.bytes), isHex: true);
      default:
        return item;
    }
  }

  void _fill(CosDictionary copy, CosDictionary from) {
    from.entries.forEach((key, item) {
      // A certificate signature is broken by the rewrite, but its contents
      // must stay readable as they are.
      copy[key] = StandardSecurityHandler.isSignatureContents(from, key)
          ? source.resolve(item)
          : value(item);
    });
  }

  CosObject _stream(CosStream stream, CosReference? from) {
    final data = encrypt(stream.rawBytes);
    final copy = CosStream(CosDictionary(), data);
    final reference = _add(copy);
    if (from != null) _done[from] = reference;
    stream.dictionary.entries.forEach((key, item) {
      if (key != 'Length') copy.dictionary[key] = value(item);
    });
    copy.dictionary['Length'] = CosInteger(data.length);
    return reference;
  }
}
