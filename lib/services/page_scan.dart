// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../domain/library.dart';
import 'ocr/line_recognizer.dart';
import 'ocr/page_reader.dart';

// Everything here is plain Dart without plugins, so it can run in an isolate.

/// How a photographed page is cleaned up.
enum ScanStyle { original, clean, blackAndWhite }

/// The four corners of a page in a photo, as fractions of its size: top-left,
/// top-right, bottom-right, bottom-left, each x then y.
class PageCorners {
  PageCorners(List<double> values) : values = List.unmodifiable(values) {
    if (values.length != 8 ||
        values.any((v) => !v.isFinite || v < 0 || v > 1)) {
      throw const LibraryFormatException('Invalid page corners.');
    }
  }
  static final full = PageCorners(const [0, 0, 1, 0, 1, 1, 0, 1]);
  final List<double> values;

  bool get isFull {
    const all = [0, 0, 1, 0, 1, 1, 0, 1];
    for (var i = 0; i < 8; i++) {
      if ((values[i] - all[i]).abs() > 0.002) return false;
    }
    return true;
  }

  PageCorners moved(int corner, double x, double y) => PageCorners(
    [...values]
      ..[corner * 2] = x.clamp(0.0, 1.0)
      ..[corner * 2 + 1] = y.clamp(0.0, 1.0),
  );

  /// Turned with its picture, a quarter turn clockwise.
  PageCorners turned() => PageCorners([
    for (final i in const [3, 0, 1, 2]) ...[
      1 - values[i * 2 + 1],
      values[i * 2],
    ],
  ]);

  /// Whether the corners go round in order without crossing.
  bool get isConvex {
    for (var i = 0; i < 4; i++) {
      final a = i * 2, b = (i + 1) % 4 * 2, c = (i + 2) % 4 * 2;
      final cross =
          (values[b] - values[a]) * (values[c + 1] - values[b + 1]) -
          (values[b + 1] - values[a + 1]) * (values[c] - values[b]);
      if (cross <= 0.0005) return false;
    }
    return true;
  }
}

/// A picture ready for the scan screen: upright, not too large, as a JPEG.
class ScanPhoto {
  const ScanPhoto(this.jpeg, this.width, this.height, this.corners);
  final Uint8List jpeg;
  final int width, height;

  /// The page found in the photo, or the full picture when none stood out.
  final PageCorners corners;
}

const _maxSide = 2600;

/// Largest picture file that is read.
const maxPictureBytes = 40 * 1024 * 1024;

img.Image _decode(Uint8List bytes) {
  img.Image? image;
  if (bytes.length <= maxPictureBytes) {
    try {
      final decoder = img.findDecoderForData(bytes);
      final info = decoder?.startDecode(bytes);
      if (info != null && info.width * info.height <= 80000000) {
        image = decoder!.decode(bytes, frame: 0);
      }
    } on Object {
      image = null;
    }
  }
  if (image == null || image.width < 8 || image.height < 8) {
    throw const LibraryFormatException('This picture cannot be used.');
  }
  if (image.hasPalette || image.format != img.Format.uint8) {
    image = image.convert(
      format: img.Format.uint8,
      numChannels: image.hasAlpha ? 4 : 3,
    );
  }
  return img.bakeOrientation(image);
}

/// Reads any picture the app accepts and looks for a page in it.
ScanPhoto prepareScanPhoto(Uint8List bytes, {bool findPage = true}) {
  var image = _decode(bytes);
  if (image.hasAlpha) {
    // JPEG has no clear areas; show them as white paper.
    image = img.compositeImage(
      img.fill(
        img.Image(width: image.width, height: image.height),
        color: img.ColorRgb8(255, 255, 255),
      ),
      image,
    );
  }
  final side = math.max(image.width, image.height);
  if (side > _maxSide) {
    image = img.copyResize(
      image,
      width: image.width * _maxSide ~/ side,
      height: image.height * _maxSide ~/ side,
      interpolation: img.Interpolation.average,
    );
  }
  return ScanPhoto(
    img.encodeJpg(image, quality: 92),
    image.width,
    image.height,
    findPage ? findCorners(image) : PageCorners.full,
  );
}

/// Turns a prepared picture a quarter turn clockwise.
ScanPhoto turnScan(ScanPhoto photo) {
  final image = img.copyRotate(_decode(photo.jpeg), angle: 90);
  return ScanPhoto(
    img.encodeJpg(image, quality: 92),
    image.width,
    image.height,
    photo.corners.turned(),
  );
}

/// Cuts the page out of a prepared picture, makes it straight and applies
/// [style]. Returns a JPEG, or a PNG for black and white.
Uint8List finishScan(Uint8List jpeg, PageCorners corners, ScanStyle style) {
  if (corners.isFull && style == ScanStyle.original) return jpeg;
  if (!corners.isConvex) {
    throw const LibraryFormatException('Invalid page corners.');
  }
  var image = _decode(jpeg);
  if (!corners.isFull) image = _straighten(image, corners);
  switch (style) {
    case ScanStyle.original:
      return img.encodeJpg(image, quality: 88);
    case ScanStyle.clean:
      _whitenPaper(image);
      return img.encodeJpg(image, quality: 85);
    case ScanStyle.blackAndWhite:
      final even = evenLight(toGray(image));
      final ink = findInk(even);
      final page = img.Image(
        width: image.width,
        height: image.height,
        format: img.Format.uint1,
        numChannels: 1,
      );
      for (final p in page) {
        p.r = ink[p.y * image.width + p.x] == 0 ? 1 : 0;
      }
      return img.encodePng(
        page.convert(format: img.Format.uint8, numChannels: 1),
      );
  }
}

GrayImage toGray(img.Image image) {
  final gray = GrayImage(image.width, image.height);
  var i = 0;
  for (final p in image) {
    gray.pixels[i++] = (p.r * 77 + p.g * 151 + p.b * 28).toInt() >> 8;
  }
  return gray;
}

/// Evens out shadows, keeping colours.
void _whitenPaper(img.Image image) {
  final gray = toGray(image), even = evenLight(gray);
  var i = 0;
  for (final p in image) {
    final before = math.max(gray.pixels[i].toInt(), 1), after = even.pixels[i];
    i++;
    final gain = after / before;
    p.r = math.min(255, p.r * gain);
    p.g = math.min(255, p.g * gain);
    p.b = math.min(255, p.b * gain);
  }
}

img.Image _straighten(img.Image image, PageCorners corners) {
  final v = corners.values;
  final x = [for (var i = 0; i < 4; i++) v[i * 2] * (image.width - 1)];
  final y = [for (var i = 0; i < 4; i++) v[i * 2 + 1] * (image.height - 1)];
  double side(int a, int b) =>
      math.sqrt(math.pow(x[a] - x[b], 2) + math.pow(y[a] - y[b], 2));
  final width = math.max(8, math.max(side(0, 1), side(3, 2)).round());
  final height = math.max(8, math.max(side(0, 3), side(1, 2)).round());

  // The perspective map from the unit square to the four corners.
  final dx1 = x[1] - x[2], dx2 = x[3] - x[2], sx = x[0] - x[1] + x[2] - x[3];
  final dy1 = y[1] - y[2], dy2 = y[3] - y[2], sy = y[0] - y[1] + y[2] - y[3];
  final det = dx1 * dy2 - dx2 * dy1;
  final g = (sx * dy2 - dx2 * sy) / det, h = (dx1 * sy - sx * dy1) / det;
  final a = x[1] - x[0] + g * x[1], b = x[3] - x[0] + h * x[3];
  final d = y[1] - y[0] + g * y[1], e = y[3] - y[0] + h * y[3];

  final source = image.convert(numChannels: 3).toUint8List();
  final out = Uint8List(width * height * 3);
  final stride = image.width * 3;
  var o = 0;
  for (var row = 0; row < height; row++) {
    final t = row / (height - 1);
    for (var column = 0; column < width; column++) {
      final u = column / (width - 1);
      final w = g * u + h * t + 1;
      final px = ((a * u + b * t + x[0]) / w).clamp(0.0, image.width - 1.001);
      final py = ((d * u + e * t + y[0]) / w).clamp(0.0, image.height - 1.001);
      final ix = px.toInt(), iy = py.toInt();
      final fx = px - ix, fy = py - iy;
      final at = iy * stride + ix * 3;
      for (var c = 0; c < 3; c++) {
        final top = source[at + c] + (source[at + c + 3] - source[at + c]) * fx;
        final low = at + stride + c;
        final bottom = source[low] + (source[low + 3] - source[low]) * fx;
        out[o++] = (top + (bottom - top) * fy + 0.5).toInt();
      }
    }
  }
  return img.Image.fromBytes(
    width: width,
    height: height,
    bytes: out.buffer,
    numChannels: 3,
  );
}

/// Looks for one large bright sheet against a darker background. Returns the
/// full picture when nothing fits a page well enough.
PageCorners findCorners(img.Image image) {
  const long = 240;
  final side = math.max(image.width, image.height);
  final scale = side > long ? long / side : 1.0;
  final small = toGray(image).scaledTo(
    math.max(8, (image.width * scale).round()),
    math.max(8, (image.height * scale).round()),
  );
  final w = small.width, h = small.height;
  final blurred = _blur(small);
  final cut = _otsu(blurred);
  if (cut == null) return PageCorners.full;

  // The largest bright area.
  final area = Int32List(w * h);
  var best = <int>[];
  for (var start = 0; start < area.length; start++) {
    if (area[start] != 0 || blurred[start] <= cut) continue;
    final found = <int>[start];
    area[start] = 1;
    for (var i = 0; i < found.length; i++) {
      final at = found[i], px = at % w;
      for (final next in [
        if (px > 0) at - 1,
        if (px < w - 1) at + 1,
        if (at >= w) at - w,
        if (at < w * (h - 1)) at + w,
      ]) {
        if (area[next] == 0 && blurred[next] > cut) {
          area[next] = 1;
          found.add(next);
        }
      }
    }
    if (found.length > best.length) best = found;
  }
  if (best.length < w * h * 0.2) return PageCorners.full;

  final hull = _hull([for (final i in best) (i % w, i ~/ w)]);
  final quad = _largestQuad(hull);
  if (quad == null) return PageCorners.full;
  final size = _area(quad);
  // A sheet fills its outline, apart from print on it, and does not simply
  // cover the whole photo.
  if (size < w * h * 0.2 ||
      size < _area(hull) * 0.88 ||
      best.length < size * 0.6) {
    return PageCorners.full;
  }
  // In order from the top-left, clockwise on screen.
  final cx = quad.fold(0.0, (s, p) => s + p.$1) / 4;
  final cy = quad.fold(0.0, (s, p) => s + p.$2) / 4;
  final around = [...quad]
    ..sort(
      (p, q) => math
          .atan2(p.$2 - cy, p.$1 - cx)
          .compareTo(math.atan2(q.$2 - cy, q.$1 - cx)),
    );
  var first = 0;
  for (var i = 1; i < 4; i++) {
    if (around[i].$1 + around[i].$2 < around[first].$1 + around[first].$2) {
      first = i;
    }
  }
  // Paper ends at an edge; a brightness that fades slowly is not a sheet.
  var sharp = 0;
  for (var i = 0; i < 4; i++) {
    final a = around[i], b = around[(i + 1) % 4];
    var step = 0.0;
    for (var t = 1; t < 10; t++) {
      final x = a.$1 + (b.$1 - a.$1) * t / 10;
      final y = a.$2 + (b.$2 - a.$2) * t / 10;
      final away = math.max(
        1.0,
        math.sqrt(math.pow(x - cx, 2) + math.pow(y - cy, 2)),
      );
      int at(double by) {
        final px = (x + (x - cx) / away * by).round().clamp(0, w - 1);
        final py = (y + (y - cy) / away * by).round().clamp(0, h - 1);
        return blurred[py * w + px];
      }

      step += at(-5) - at(5);
    }
    if (step / 9 > 25) sharp++;
  }
  if (sharp < 3) return PageCorners.full;
  // Slightly inside, so no strip of table shows along the edges.
  double inside(int v, double middle, int most) =>
      ((v + (middle - v).sign * 1.5) / most).clamp(0.0, 1.0);
  final corners = PageCorners([
    for (var i = 0; i < 4; i++) ...[
      inside(around[(first + i) % 4].$1, cx, w - 1),
      inside(around[(first + i) % 4].$2, cy, h - 1),
    ],
  ]);
  if (!corners.isConvex || size > w * h * 0.97) return PageCorners.full;
  return corners;
}

Uint8List _blur(GrayImage image) {
  final w = image.width, h = image.height;
  final out = Uint8List(w * h);
  // Taking the brightest nearby point first hides thin print on the page.
  final bright = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var most = 0;
      for (var j = math.max(0, y - 1); j <= math.min(h - 1, y + 1); j++) {
        for (var i = math.max(0, x - 1); i <= math.min(w - 1, x + 1); i++) {
          most = math.max(most, image.pixels[j * w + i]);
        }
      }
      bright[y * w + x] = most;
    }
  }
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var sum = 0, count = 0;
      for (var j = math.max(0, y - 1); j <= math.min(h - 1, y + 1); j++) {
        for (var i = math.max(0, x - 1); i <= math.min(w - 1, x + 1); i++) {
          sum += bright[j * w + i];
          count++;
        }
      }
      out[y * w + x] = sum ~/ count;
    }
  }
  return out;
}

/// The brightness that best separates two groups, or null when the picture
/// has only one.
int? _otsu(Uint8List pixels) {
  final counts = Int32List(256);
  for (final p in pixels) {
    counts[p]++;
  }
  final total = pixels.length;
  var sum = 0.0;
  for (var i = 0; i < 256; i++) {
    sum += i * counts[i];
  }
  var below = 0, belowSum = 0.0, best = 0.0, gap = 0.0;
  int? cut;
  for (var i = 0; i < 255; i++) {
    below += counts[i];
    belowSum += i * counts[i];
    if (below == 0 || below == total) continue;
    final low = belowSum / below, high = (sum - belowSum) / (total - below);
    final score = below * (total - below) * (high - low) * (high - low);
    if (score > best) {
      best = score.toDouble();
      gap = high - low;
      cut = i;
    }
  }
  return gap < 30 ? null : cut;
}

List<(int, int)> _hull(List<(int, int)> points) {
  points.sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
  int cross((int, int) o, (int, int) a, (int, int) b) =>
      (a.$1 - o.$1) * (b.$2 - o.$2) - (a.$2 - o.$2) * (b.$1 - o.$1);
  List<(int, int)> half(Iterable<(int, int)> list) {
    final out = <(int, int)>[];
    for (final p in list) {
      while (out.length > 1 && cross(out[out.length - 2], out.last, p) <= 0) {
        out.removeLast();
      }
      out.add(p);
    }
    return out..removeLast();
  }

  return [...half(points), ...half(points.reversed)];
}

double _area(List<(int, int)> points) {
  var sum = 0.0;
  for (var i = 0; i < points.length; i++) {
    final a = points[i], b = points[(i + 1) % points.length];
    sum += a.$1 * b.$2 - b.$1 * a.$2;
  }
  return sum.abs() / 2;
}

/// The four outline points that enclose the most.
List<(int, int)>? _largestQuad(List<(int, int)> hull) {
  var points = hull;
  if (points.length < 4) return null;
  if (points.length > 48) {
    final step = points.length / 48;
    points = [for (var i = 0; i < 48; i++) points[(i * step).floor()]];
  }
  final n = points.length;
  double triangle(int a, int b, int c) =>
      ((points[b].$1 - points[a].$1) * (points[c].$2 - points[a].$2) -
              (points[b].$2 - points[a].$2) * (points[c].$1 - points[a].$1))
          .abs() /
      2;
  var best = 0.0;
  List<(int, int)>? result;
  for (var a = 0; a < n - 2; a++) {
    for (var c = a + 2; c < n; c++) {
      var left = 0.0, right = 0.0, b = -1, d = -1;
      for (var i = a + 1; i < c; i++) {
        final t = triangle(a, i, c);
        if (t > left) (left, b) = (t, i);
      }
      for (var i = c + 1; i < n + a; i++) {
        final t = triangle(a, i % n, c);
        if (t > right) (right, d) = (t, i % n);
      }
      if (b >= 0 && d >= 0 && left + right > best) {
        best = left + right;
        result = [points[a], points[b], points[c], points[d]];
      }
    }
  }
  return result;
}

/// Lifts a signature off a photo of paper: the ink on a clear background,
/// cropped to size. Returns a PNG and its width divided by its height.
(Uint8List, double) signatureFromPhoto(Uint8List bytes) {
  var image = _decode(bytes);
  final side = math.max(image.width, image.height);
  if (side > 1400) {
    image = img.copyResize(
      image,
      width: image.width * 1400 ~/ side,
      height: image.height * 1400 ~/ side,
      interpolation: img.Interpolation.average,
    );
  }
  // A signature that already has a clear background is kept as it is.
  final clear =
      image.hasAlpha &&
      image.any((p) => p.a < 20) &&
      image.any((p) => p.a > 200);
  final w = image.width, h = image.height;
  final strength = Uint8List(w * h);
  if (clear) {
    for (final p in image) {
      strength[p.y * w + p.x] = p.a.toInt();
    }
  } else {
    final even = evenLight(toGray(image));
    for (var i = 0; i < strength.length; i++) {
      strength[i] = ((215 - even.pixels[i]) * 255 / 130).clamp(0, 255).toInt();
    }
  }
  // Rows and columns with only specks do not count as part of the signature.
  final rows = Int32List(h), columns = Int32List(w);
  for (var i = 0; i < strength.length; i++) {
    if (strength[i] > 110) {
      rows[i ~/ w]++;
      columns[i % w]++;
    }
  }
  (int, int)? span(Int32List counts) {
    final first = counts.indexWhere((c) => c > 1);
    if (first < 0) return null;
    return (first, counts.lastIndexWhere((c) => c > 1));
  }

  final across = span(columns), down = span(rows);
  final ink = rows.fold(0, (s, c) => s + c);
  if (across == null || down == null || ink < 60 || ink > w * h * 0.5) {
    throw const LibraryFormatException('No signature was found.');
  }
  final left = math.max(0, across.$1 - 6), top = math.max(0, down.$1 - 6);
  final right = math.min(w, across.$2 + 7), bottom = math.min(h, down.$2 + 7);
  final out = img.Image(
    width: right - left,
    height: bottom - top,
    numChannels: 4,
  );
  for (final p in out) {
    final from = image.getPixel(p.x + left, p.y + top);
    final a = strength[(p.y + top) * w + p.x + left];
    p
      ..r = from.r
      ..g = from.g
      ..b = from.b
      ..a = a;
  }
  final fitted = out.width > 900 ? img.copyResize(out, width: 900) : out;
  return (img.encodePng(fitted), fitted.width / fitted.height);
}

/// A PNG or JPEG that can be put in a PDF as it is, or one made from a
/// picture in another format or that is lying on its side.
(Uint8List, double) pictureForPage(Uint8List bytes) {
  var image = _decode(bytes);
  final side = math.max(image.width, image.height);
  if (side > 2000) {
    image = img.copyResize(
      image,
      width: image.width * 2000 ~/ side,
      height: image.height * 2000 ~/ side,
      interpolation: img.Interpolation.average,
    );
  }
  return (
    image.hasAlpha ? img.encodePng(image) : img.encodeJpg(image, quality: 88),
    image.width / image.height,
  );
}
