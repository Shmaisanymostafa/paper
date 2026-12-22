// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cave_paper/data/signature_store.dart';
import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/domain/page_list.dart';
import 'package:cave_paper/domain/page_marks.dart';
import 'package:cave_paper/services/page_scan.dart';
import 'package:cave_paper/ui/signatures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'editing_fixtures.dart';

void main() {
  final refused = throwsA(isA<LibraryFormatException>());

  test('finds the paper in a photo and cuts it out straight', () {
    final photo = prepareScanPhoto(photoOfPaper());
    const expected = [90, 110, 500, 80, 530, 700, 70, 720];
    for (var i = 0; i < 8; i++) {
      final size = i.isEven ? 600 : 800;
      expect(photo.corners.values[i] * size, closeTo(expected[i], 12));
    }
    final page = img.decodeJpg(
      finishScan(photo.jpeg, photo.corners, ScanStyle.clean),
    )!;
    expect(page.width, closeTo(460, 15));
    expect(page.height, closeTo(620, 15));
    // The table is gone and the paper is white.
    for (final (x, y) in [
      (6, 6),
      (page.width - 7, 6),
      (6, page.height - 7),
      (page.width - 7, page.height - 7),
    ]) {
      expect(page.getPixel(x, y).g, greaterThan(200));
    }
    final plain = img.decodePng(
      finishScan(photo.jpeg, photo.corners, ScanStyle.blackAndWhite),
    )!;
    expect(plain.every((p) => p.r == 0 || p.r == 255), isTrue);
    final black = plain.where((p) => p.r == 0).length;
    expect(black / (plain.width * plain.height), inInclusiveRange(0.005, 0.1));
  });

  test('a picture without a page is kept whole', () {
    final picture = img.Image(width: 300, height: 200);
    for (final p in picture) {
      p.setRgb(p.x * 255 ~/ 300, 120, p.y);
    }
    final jpeg = img.encodeJpg(picture);
    final photo = prepareScanPhoto(jpeg);
    expect(photo.corners.isFull, isTrue);
    expect(
      finishScan(photo.jpeg, photo.corners, ScanStyle.original),
      photo.jpeg,
    );
    expect(() => prepareScanPhoto(Uint8List.fromList([1, 2, 3])), refused);
  });

  test('turning a photo turns its corners', () {
    final photo = prepareScanPhoto(photoOfPaper());
    final turned = turnScan(photo);
    expect((turned.width, turned.height), (photo.height, photo.width));
    expect(turned.corners.isConvex, isTrue);
    var back = turned.corners;
    for (var i = 0; i < 3; i++) {
      back = back.turned();
    }
    for (var i = 0; i < 8; i++) {
      expect(back.values[i], closeTo(photo.corners.values[i], 1e-9));
    }
    final again = findCorners(img.decodeJpg(turned.jpeg)!);
    for (var i = 0; i < 8; i++) {
      expect(again.values[i], closeTo(turned.corners.values[i], 0.03));
    }
  });

  test('crossed corners are refused', () {
    final crossed = PageCorners(const [0, 0, 1, 1, 1, 0, 0, 1]);
    expect(crossed.isConvex, isFalse);
    expect(() => finishScan(photoOfPaper(), crossed, ScanStyle.clean), refused);
    expect(() => PageCorners(const [0, 0]), refused);
  });

  test('lifts a signature off its paper', () {
    final (png, ratio) = signatureFromPhoto(photoOfSignature());
    final signature = img.decodePng(png)!;
    expect(ratio, closeTo(290 / 130, 0.25));
    expect(signature.getPixel(1, 1).a, lessThan(20));
    expect(signature.map((p) => p.a).reduce(math.max), greaterThan(200));
    final blank = img.Image(width: 300, height: 200);
    img.fill(blank, color: img.ColorRgb8(230, 230, 225));
    expect(() => signatureFromPhoto(img.encodeJpg(blank)), refused);
  });

  test('a drawn signature is cropped to its strokes', () {
    final signature = signatureFromStrokes(
      const [
        [Offset(100, 100), Offset(200, 60), Offset(300, 100)],
        [Offset(5, 5)],
      ],
      id: 'abcdefgh',
      color: 0,
    );
    expect(signature.strokes, hasLength(1));
    expect(signature.strokes.single.every((v) => v >= 0 && v <= 1), isTrue);
    expect(
      () => signatureFromStrokes(
        const [
          [Offset(1, 1), Offset(2, 2)],
        ],
        id: 'abcdefgh',
        color: 0,
      ),
      refused,
    );
  });

  test('signatures are kept, limited, deleted and survive damage', () async {
    final folder = await Directory.systemTemp.createTemp('paper-signatures-');
    try {
      final store = SignatureStore(folder);
      expect(await store.load(), isEmpty);
      Signature drawn(String id) => Signature(
        id: id,
        aspectRatio: 2.5,
        strokes: const [
          [0, 0.5, 1, 0.25],
        ],
      );
      await store.add(drawn('firstone'));
      await store.add(
        Signature(
          id: 'secondone',
          aspectRatio: 3,
          image: Uint8List.fromList([1, 2, 3]),
        ),
      );
      final loaded = await SignatureStore(folder).load();
      expect(loaded.map((s) => s.id), ['secondone', 'firstone']);
      expect(loaded.first.image, [1, 2, 3]);
      expect(loaded.last.strokes.single, [0, 0.5, 1, 0.25]);
      expect((await store.remove('secondone')).single.id, 'firstone');
      for (var i = 1; i < SignatureStore.maxSignatures; i++) {
        await store.add(drawn(SignatureStore.newId()));
      }
      await expectLater(store.add(drawn('onetoomany')), refused);

      final file = File('${folder.path}/signatures.json');
      await file.writeAsString('{broken');
      expect(await store.load(), isEmpty);
      expect(
        folder.listSync().where((f) => f.path.contains('.damaged-')),
        hasLength(1),
      );
    } finally {
      await folder.delete(recursive: true);
    }
  });

  test('page lists', () {
    expect(parsePageList('1-3, 5', 9), [1, 2, 3, 5]);
    expect(parsePageList('٣–٤، ١', 9), [1, 3, 4]);
    for (final bad in ['', '0', '10', '3-1', '1,,2', 'a', '1-', '1-99999999']) {
      expect(parsePageList(bad, 9), isNull, reason: bad);
    }
  });
}
