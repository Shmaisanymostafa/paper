import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';

void main() {
  test(
    'copy and print permissions are not mistaken for each other',
    () async {
      final dir = await Directory.systemTemp.createTemp('paper-permissions-');
      addTearDown(() => dir.delete(recursive: true));
      await pdfrxInitialize(tmpPath: dir.path);
      for (final (name, copy, print) in [
        ('print-only', false, true),
        ('copy-only', true, false),
        ('assembly-restricted', false, false),
      ]) {
        final pdf = await PdfDocument.openFile('test/fixtures/$name.pdf');
        try {
          final permissions = pdf.permissions!;
          expect(permissions.allowsCopying, copy, reason: name);
          expect(permissions.allowsPrinting, print, reason: name);
          expect(permissions.allowsDocumentAssembly, isFalse, reason: name);
        } finally {
          await pdf.dispose();
        }
      }
    },
    skip: Platform.environment['PDFIUM_PATH'] == null
        ? 'Set PDFIUM_PATH to the native library for this headless test.'
        : false,
  );
}
