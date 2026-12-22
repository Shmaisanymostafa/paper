// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:io';
import 'dart:typed_data';

import 'package:cave_paper/services/pdf_drawing.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart' as pf;
import 'package:pdf/widgets.dart' as pw;

Uint8List _font(String name) =>
    File('assets/fonts/$name.ttf').readAsBytesSync();

/// The bundled fonts, read from the source tree.
DrawingFonts testFonts() => DrawingFonts(
  latin: _font('IBMPlexSans-Regular'),
  latinBold: _font('IBMPlexSans-SemiBold'),
  arabic: _font('IBMPlexSansArabic-Regular'),
  arabicBold: _font('IBMPlexSansArabic-Bold'),
);

Uint8List samplePdf() => File('assets/sample.pdf').readAsBytesSync();

/// A form with a text field, a filled field, a check box and a drop-down.
Future<Uint8List> formPdf() async {
  final doc = pw.Document()
    ..addPage(
      pw.Page(
        pageFormat: pf.PdfPageFormat.a4,
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text('Name'),
            pw.SizedBox(
              width: 200,
              height: 20,
              child: pw.TextField(name: 'name'),
            ),
            pw.Text('City'),
            pw.SizedBox(
              width: 200,
              height: 20,
              child: pw.TextField(name: 'city', value: 'Cairo'),
            ),
            pw.Checkbox(name: 'agree', value: false),
            pw.ChoiceField(
              name: 'color',
              width: 120,
              height: 20,
              items: ['Red', 'Green'],
              value: 'Red',
            ),
          ],
        ),
      ),
    );
  return doc.save();
}

/// A bright sheet lying slightly turned on a dark table, with some print.
Uint8List photoOfPaper() {
  final photo = img.Image(width: 600, height: 800);
  img.fill(photo, color: img.ColorRgb8(70, 50, 40));
  img.fillPolygon(
    photo,
    vertices: [
      img.Point(90, 110),
      img.Point(500, 80),
      img.Point(530, 700),
      img.Point(70, 720),
    ],
    color: img.ColorRgb8(235, 232, 225),
  );
  for (var y = 200; y < 600; y += 40) {
    img.drawLine(
      photo,
      x1: 150,
      y1: y,
      x2: 430,
      y2: y,
      color: img.ColorRgb8(40, 40, 40),
      thickness: 4,
    );
  }
  return img.encodeJpg(photo, quality: 92);
}

/// Dark ink on light paper.
Uint8List photoOfSignature() {
  final photo = img.Image(width: 600, height: 400);
  img.fill(photo, color: img.ColorRgb8(225, 222, 210));
  const points = [(150, 250), (200, 140), (250, 260), (320, 150), (430, 230)];
  for (var i = 1; i < points.length; i++) {
    img.drawLine(
      photo,
      x1: points[i - 1].$1,
      y1: points[i - 1].$2,
      x2: points[i].$1,
      y2: points[i].$2,
      color: img.ColorRgb8(25, 35, 110),
      thickness: 6,
    );
  }
  return img.encodeJpg(photo, quality: 92);
}
