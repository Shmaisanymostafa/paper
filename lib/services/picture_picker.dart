// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart' as fs;
import 'package:image_picker/image_picker.dart' as ip;

import 'page_scan.dart' show maxPictureBytes;

/// The system camera and photo or file pickers. The app sees only the
/// pictures the person takes or chooses.
class PicturePicker {
  const PicturePicker();

  bool get hasCamera => Platform.isAndroid || Platform.isIOS;
  bool get hasGallery => hasCamera;

  // The system hands over an upright JPEG no larger than a scan needs, which
  // also covers formats such as HEIC.
  static const _side = 3000.0;
  static const _quality = 92;

  Future<Uint8List?> takePhoto() async {
    final file = await ip.ImagePicker().pickImage(
      source: ip.ImageSource.camera,
      maxWidth: _side,
      maxHeight: _side,
      imageQuality: _quality,
      requestFullMetadata: false,
    );
    return file == null ? null : await _read(file);
  }

  Future<List<Uint8List?>> choosePhotos({bool multiple = true}) async {
    final picker = ip.ImagePicker();
    if (!multiple) {
      final file = await picker.pickImage(
        source: ip.ImageSource.gallery,
        maxWidth: _side,
        maxHeight: _side,
        imageQuality: _quality,
        requestFullMetadata: false,
      );
      return [if (file != null) await _read(file)];
    }
    final files = await picker.pickMultiImage(
      maxWidth: _side,
      maxHeight: _side,
      imageQuality: _quality,
      requestFullMetadata: false,
    );
    return [for (final file in files) await _read(file)];
  }

  Future<List<Uint8List?>> chooseFiles({bool multiple = true}) async {
    const types = [
      fs.XTypeGroup(
        label: 'Pictures',
        extensions: ['jpg', 'jpeg', 'png'],
        mimeTypes: ['image/jpeg', 'image/png'],
        uniformTypeIdentifiers: ['public.jpeg', 'public.png'],
      ),
    ];
    final files = multiple
        ? await fs.openFiles(acceptedTypeGroups: types)
        : [?await fs.openFile(acceptedTypeGroups: types)];
    return [for (final file in files) await _read(file)];
  }

  /// Photos taken just before Android closed the app to save memory.
  Future<List<Uint8List?>> recoverLost() async {
    if (!Platform.isAndroid) return const [];
    final lost = await ip.ImagePicker().retrieveLostData();
    return [
      for (final file in lost.files ?? const <ip.XFile>[]) await _read(file),
    ];
  }

  /// Null when the file is too large to use.
  static Future<Uint8List?> _read(fs.XFile file) async =>
      await file.length() > maxPictureBytes ? null : await file.readAsBytes();
}
