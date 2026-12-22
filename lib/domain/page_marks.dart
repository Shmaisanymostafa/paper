// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:typed_data';

import 'library.dart';

/// A box on a page as it is shown: points from the top-left corner, with the
/// page's own rotation already applied.
class PageBox {
  const PageBox(this.left, this.top, this.width, this.height);
  final double left, top, width, height;
  double get right => left + width;
  double get bottom => top + height;

  PageBox moved(double dx, double dy) =>
      PageBox(left + dx, top + dy, width, height);

  bool get isValid =>
      [left, top, width, height].every((v) => v.isFinite) &&
      width > 0 &&
      height > 0;
}

/// Something to add to one page of a new PDF copy.
sealed class PageMark {
  const PageMark(this.page, this.box);

  /// 1-based page number.
  final int page;
  final PageBox box;

  PageMark at(PageBox box);
}

/// Text written at a fixed place. Lines break only where the text does.
class TextMark extends PageMark {
  const TextMark(
    super.page,
    super.box, {
    required this.text,
    this.size = 14,
    this.color = 0x000000,
    this.bold = false,
  });
  final String text;
  final double size;

  /// 0xRRGGBB.
  final int color;
  final bool bold;

  static const maxLength = 5000;

  /// Space between baselines, as a multiple of the text size.
  static const lineHeight = 1.4;

  @override
  TextMark at(PageBox box) =>
      TextMark(page, box, text: text, size: size, color: color, bold: bold);
}

/// A JPEG or PNG picture, stretched to fill its box.
class ImageMark extends PageMark {
  const ImageMark(super.page, super.box, this.bytes);
  final Uint8List bytes;
  @override
  ImageMark at(PageBox box) => ImageMark(page, box, bytes);
}

/// A drawn or photographed signature.
class SignatureMark extends PageMark {
  const SignatureMark(super.page, super.box, this.signature);
  final Signature signature;
  @override
  SignatureMark at(PageBox box) => SignatureMark(page, box, signature);
}

/// Replaces the text inside [box] with [text]; empty text removes it.
class TextReplacement extends PageMark {
  const TextReplacement(
    super.page,
    super.box, {
    required this.original,
    required this.text,
  });
  final String original;
  final String text;
  @override
  TextReplacement at(PageBox box) =>
      TextReplacement(page, box, original: original, text: text);
}

/// An area whose content is removed for good and painted black.
class BlackoutMark extends PageMark {
  const BlackoutMark(super.page, super.box);
  @override
  BlackoutMark at(PageBox box) => BlackoutMark(page, box);
}

/// A signature kept on this device for reuse. Either pen strokes, with
/// points as fractions of the signature's box, or a PNG with a clear
/// background. This is a picture of a signature, not a certificate.
class Signature {
  Signature({
    required this.id,
    required this.aspectRatio,
    List<List<double>> strokes = const [],
    this.image,
    this.color = 0x1B2A6B,
    this.weight = 0.02,
  }) : strokes = [for (final s in strokes) List.unmodifiable(s)] {
    if (!idPattern.hasMatch(id) ||
        !aspectRatio.isFinite ||
        aspectRatio < 0.05 ||
        aspectRatio > 50 ||
        strokes.isEmpty == (image == null) ||
        strokes.length > 300 ||
        strokes.any(
          (s) =>
              s.length < 4 ||
              s.length.isOdd ||
              s.length > 4000 ||
              s.any((v) => !v.isFinite || v < 0 || v > 1),
        ) ||
        (image != null && image!.length > maxImageBytes) ||
        !weight.isFinite ||
        weight <= 0 ||
        weight > 0.2 ||
        color < 0 ||
        color > 0xFFFFFF) {
      throw const LibraryFormatException('Invalid signature.');
    }
  }

  static final idPattern = RegExp(r'^[a-z0-9]{8,40}$');
  static const maxImageBytes = 2 * 1024 * 1024;

  final String id;

  /// Width divided by height.
  final double aspectRatio;
  final List<List<double>> strokes;
  final Uint8List? image;
  final int color;

  /// Pen width as a fraction of the signature's width.
  final double weight;
}

/// A value typed or chosen for a form field.
class FormValue {
  const FormValue.text(String this.text) : checked = null, choices = null;
  const FormValue.check(bool this.checked) : text = null, choices = null;
  const FormValue.choice(List<String> this.choices)
    : text = null,
      checked = null;
  final String? text;
  final bool? checked;
  final List<String>? choices;
}

enum FormFieldKind { text, checkBox, radio, dropDown, list }

/// A form field that can be filled in, with where it appears.
class FormFieldInfo {
  const FormFieldInfo({
    required this.name,
    required this.label,
    required this.kind,
    required this.places,
    this.value = '',
    this.checked = false,
    this.selected = const [],
    this.options = const [],
    this.multiline = false,
    this.maxLength,
    this.multiple = false,
    this.required = false,
    this.editable = false,
  });
  final String name;
  final String label;
  final FormFieldKind kind;
  final List<FormFieldPlace> places;
  final String value;
  final bool checked;
  final List<String> selected;

  /// Stored value and shown text of each choice.
  final List<(String, String)> options;
  final bool multiline;
  final int? maxLength;
  final bool multiple;
  final bool required;

  /// A drop-down that also accepts typed text.
  final bool editable;
}

class FormFieldPlace {
  const FormFieldPlace(this.page, this.box, [this.option]);

  /// 1-based page number.
  final int page;
  final PageBox box;

  /// The radio choice this place stands for.
  final String? option;
}

/// Where page numbers go.
enum PageNumberPlace {
  topLeft,
  topCenter,
  topRight,
  bottomLeft,
  bottomCenter,
  bottomRight;

  bool get isTop => index < 3;
  int get column => index % 3;
}

class PageNumberOptions {
  const PageNumberOptions({
    this.place = PageNumberPlace.bottomCenter,
    this.firstPage = 1,
    this.startAt = 1,
    this.showTotal = false,
    this.arabicDigits = false,
    this.size = 11,
  });
  final PageNumberPlace place;

  /// First page to number, so a cover can stay clean.
  final int firstPage;
  final int startAt;
  final bool showTotal;
  final bool arabicDigits;
  final double size;

  String label(int page, int pageCount) {
    final number = page - firstPage + startAt;
    final total = pageCount - firstPage + startAt;
    final text = showTotal ? '$number / $total' : '$number';
    if (!arabicDigits) return text;
    return String.fromCharCodes([
      for (final c in text.codeUnits)
        c >= 0x30 && c <= 0x39 ? c - 0x30 + 0x660 : c,
    ]);
  }
}

class WatermarkOptions {
  const WatermarkOptions({
    required this.text,
    this.opacity = 0.2,
    this.color = 0x808080,
    this.diagonal = true,
  });
  final String text;
  final double opacity;
  final int color;
  final bool diagonal;
  static const maxLength = 80;
}

enum CompressionLevel { lossless, balanced, smallest }
