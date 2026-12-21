import 'dart:io';
import 'dart:typed_data';

import 'package:cave_paper/services/exclusive_pdf_save.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final linkAttack in [false, true]) {
    test(
      'no-replace publication rejects ${linkAttack ? 'symlink' : 'file'} race',
      () async {
        final dir = await Directory.systemTemp.createTemp('paper-save-race-');
        try {
          final library = await Directory('${dir.path}/library').create();
          final original = File('${dir.path}/original.pdf');
          await original.writeAsString('untouched original');
          final target = '${dir.path}/copy.pdf';
          await expectLater(
            ExclusivePdfSave.save(
              path: target,
              bytes: Uint8List.fromList([1, 2, 3]),
              libraryRoot: library,
              beforePublish: () async {
                if (linkAttack) {
                  await Link(target).create(original.path);
                } else {
                  await File(target).writeAsString('concurrent existing file');
                }
              },
            ),
            throwsA(isA<FileSystemException>()),
          );
          expect(await original.readAsString(), 'untouched original');
          expect(
            await File(target).readAsString(),
            linkAttack ? 'untouched original' : 'concurrent existing file',
          );
          expect(
            await dir
                .list()
                .where((f) => f.path.contains('.paper-copy-'))
                .toList(),
            isEmpty,
          );
        } finally {
          await dir.delete(recursive: true);
        }
      },
      skip: !ExclusivePdfSave.supported,
    );
  }
  // The macOS sandbox lets the app write the chosen file but not its folder.
  Future<Directory> sandboxDenied(Directory _) async =>
      throw const FileSystemException(
        'Creation failed',
        '',
        OSError('Operation not permitted', 1),
      );
  test('saves to the chosen name when its folder is off limits', () async {
    final dir = await Directory.systemTemp.createTemp('paper-save-sandbox-');
    try {
      final library = await Directory('${dir.path}/library').create();
      final original = File('${dir.path}/original.pdf');
      await original.writeAsString('untouched original');
      Future<void> save(String path) => ExclusivePdfSave.save(
        path: path,
        bytes: Uint8List.fromList([1, 2, 3]),
        libraryRoot: library,
        createStaging: sandboxDenied,
      );
      await save('${dir.path}/copy.pdf');
      expect(await File('${dir.path}/copy.pdf').readAsBytes(), [1, 2, 3]);
      await expectLater(
        save(original.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(await original.readAsString(), 'untouched original');
      final dangling = Link('${dir.path}/dangling.pdf');
      await dangling.create('${dir.path}/missing.pdf');
      await expectLater(
        save(dangling.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(await File('${dir.path}/missing.pdf').exists(), isFalse);
    } finally {
      await dir.delete(recursive: true);
    }
  }, skip: !ExclusivePdfSave.supported);
  test('failed staging never publishes incomplete target', () async {
    final dir = await Directory.systemTemp.createTemp('paper-save-failure-');
    try {
      final library = await Directory('${dir.path}/library').create();
      final target = '${dir.path}/copy.pdf';
      await expectLater(
        ExclusivePdfSave.save(
          path: target,
          bytes: Uint8List.fromList([1, 2, 3]),
          libraryRoot: library,
          beforePublish: () async {
            throw const FileSystemException(
              'injected failure before publication',
            );
          },
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(await File(target).exists(), isFalse);
      expect(
        await dir.list().where((f) => f.path.contains('.paper-copy-')).toList(),
        isEmpty,
      );
    } finally {
      await dir.delete(recursive: true);
    }
  }, skip: !ExclusivePdfSave.supported);
}
