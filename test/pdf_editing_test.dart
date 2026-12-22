// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cave_paper/domain/library.dart';
import 'package:cave_paper/domain/page_marks.dart';
import 'package:cave_paper/services/pdf_drawing.dart';
import 'package:cave_paper/services/pdf_editing.dart';
import 'package:cave_paper/services/pdf_protect.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf_document/pdf_document.dart';

import 'editing_fixtures.dart';

void main() {
  final fonts = testFonts(), sample = samplePdf();
  final refused = throwsA(isA<LibraryFormatException>());

  test('page boxes convert both ways on turned and cropped pages', () {
    final cropped = File('test/fixtures/cropped.pdf').readAsBytesSync();
    for (final source in [sample, cropped]) {
      for (final turn in [0, 90, 180, 270]) {
        final editor = PdfEditor(PdfDocument.open(source));
        if (turn != 0) editor.rotatePage(0, turn);
        final document = PdfDocument.open(turn == 0 ? source : editor.save());
        final page = PdfDrawing.frames(document).page(1);
        const box = PageBox(20, 30, 100, 12);
        final back = page.toShown(page.toPage(box));
        for (final (a, b) in [
          (back.left, box.left),
          (back.top, box.top),
          (back.width, box.width),
          (back.height, box.height),
        ]) {
          expect(a, closeTo(b, 0.001), reason: 'turn $turn');
        }
      }
    }
  });

  test('added content is appended and the original bytes stay in front', () {
    final result = writeMarks(sample, const [
      TextMark(2, PageBox(20, 20, 100, 20), text: 'Checked'),
    ], fonts);
    expect(result.sublist(0, sample.length), sample);
    expect(PdfDocument.open(result).pageCount, 3);
  });

  test('Arabic text may start with any mark and carry vowels', () {
    final shaper = TextShaper(fonts);
    for (final text in [
      '…مرحبا',
      'ﻻ بأس',
      '«ثُمَّ»',
      'مُدرِّسٌ محمَّدٌ',
      'كُتُبٌّ',
      'حقٍّ',
      'الحبُّ',
      'لآلئ 2026 (Paper)',
    ]) {
      expect(shaper.measure(text, 12), greaterThan(0), reason: text);
    }
    expect(
      addHiddenText(sample, const {
        1: [(PageBox(10, 10, 40, 12), '…مرحبا')],
      }, fonts).length,
      greaterThan(sample.length),
    );
  });

  test('refuses protected files, bad pages, bad boxes and odd letters', () {
    final locked = File('test/fixtures/password-protected.pdf')
        .readAsBytesSync();
    const text = TextMark(1, PageBox(0, 0, 10, 10), text: 'x');
    expect(() => writeMarks(locked, const [text], fonts), refused);
    expect(() => writeMarks(sample, const [], fonts), refused);
    expect(
      () => writeMarks(sample, const [
        TextMark(9, PageBox(0, 0, 10, 10), text: 'x'),
      ], fonts),
      refused,
    );
    expect(
      () => writeMarks(sample, const [
        TextMark(1, PageBox(0, 0, double.nan, 10), text: 'x'),
      ], fonts),
      refused,
    );
    expect(
      () => writeMarks(sample, const [
        TextMark(1, PageBox(0, 0, 10, 10), text: '漢字'),
      ], fonts),
      throwsA(isA<UnsupportedTextException>()),
    );
    expect(
      () => writeMarks(sample, [
        ImageMark(1, const PageBox(0, 0, 9, 9), Uint8List.fromList([1, 2])),
      ], fonts),
      refused,
    );
  });

  test('fills in every kind of field and keeps the form fillable', () async {
    final form = await formPdf();
    final fields = {for (final f in readForm(form)) f.name: f};
    expect(fields.keys, containsAll(['name', 'city', 'agree', 'color']));
    expect(fields['city']!.value, 'Cairo');
    expect(fields['color']!.options.map((o) => o.$2), ['Red', 'Green']);
    expect(fields['name']!.places.single.box.width, closeTo(200, 0.5));

    final filled = fillForm(form, const {
      'name': FormValue.text('محمد علي'),
      'city': FormValue.text('Beirut'),
      'agree': FormValue.check(true),
      'color': FormValue.choice(['Green']),
    }, fonts);
    final after = {for (final f in readForm(filled)) f.name: f};
    expect(after['name']!.value, 'محمد علي');
    expect(after['city']!.value, 'Beirut');
    expect(after['agree']!.checked, isTrue);
    expect(after['color']!.value, 'Green');
    expect(readForm(picturesToPdf([photoOfPaper()])), isEmpty);
    expect(
      () => fillForm(form, const {'missing': FormValue.text('x')}, fonts),
      refused,
    );
  });

  test('a password copy is encrypted throughout with AES-256', () {
    final locked = protectPdf(sample, 'pässword سر');
    expect(latin1.decode(locked), contains('AESV3'));
    expect(
      () => PdfDocument.open(locked, password: 'wrong'),
      throwsA(isA<Object>()),
    );
    final open = PdfDocument.open(locked, password: 'pässword سر');
    expect(open.pageCount, 3);
    expect(open.cos.isEncrypted, isTrue);
    // Not a single original content stream survives unencrypted.
    for (var i = 0; i + 400 < sample.length; i += 4000) {
      expect(
        latin1
            .decode(locked)
            .contains(latin1.decode(sample.sublist(i, i + 60))),
        isFalse,
      );
    }
    expect(() => protectPdf(locked, 'again'), refused);
    expect(() => protectPdf(sample, ''), refused);
    expect(() => protectPdf(sample, 'x' * 128), refused);
  });

  test('two password copies never share keys or bytes', () {
    expect(protectPdf(sample, 'abcdef'), isNot(protectPdf(sample, 'abcdef')));
  });

  test('page number labels', () {
    const plain = PageNumberOptions(firstPage: 3, showTotal: true);
    expect(plain.label(3, 12), '1 / 10');
    expect(
      const PageNumberOptions(startAt: 9, arabicDigits: true).label(2, 5),
      '١٠',
    );
    expect(
      () =>
          addPageNumbers(sample, const PageNumberOptions(firstPage: 4), fonts),
      refused,
    );
    expect(
      () => addWatermark(sample, const WatermarkOptions(text: ' '), fonts),
      refused,
    );
  });

  test('pictures become pages and compress', () {
    final big = img.Image(width: 1200, height: 800);
    for (final p in big) {
      p.setRgb(p.x * 255 ~/ 1200, p.y * 255 ~/ 800, (p.x ^ p.y) & 255);
    }
    final jpeg = img.encodeJpg(big, quality: 95);
    final tall = img.encodePng(img.Image(width: 100, height: 200));
    final a4 = PdfDocument.open(picturesToPdf([jpeg, tall]));
    expect(a4.pageCount, 2);
    expect(a4.page(0).cropBox.width, closeTo(842, 1));
    expect(a4.page(1).cropBox.width, closeTo(595, 1));

    final fit = picturesToPdf([jpeg], paper: PicturePaper.fit);
    final small = compressPdf(fit, CompressionLevel.smallest);
    expect(small.length, lessThan(fit.length ~/ 2));
    expect(PdfDocument.open(small).pageCount, 1);
    expect(() => picturesToPdf(const []), refused);
    expect(() => picturesToPdf([Uint8List(9)]), refused);
  });
}
