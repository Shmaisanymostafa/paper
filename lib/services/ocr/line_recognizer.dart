// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// A greyscale image: 0 is black, 255 is white, one byte per pixel.
class GrayImage {
  GrayImage(this.width, this.height, [Uint8List? pixels])
    : pixels = pixels ?? Uint8List(width * height) {
    if (this.pixels.length != width * height) {
      throw ArgumentError('Pixel count does not match the image size.');
    }
  }
  final int width;
  final int height;
  final Uint8List pixels;

  /// The part of the image inside the box; anything outside is white.
  GrayImage crop(int left, int top, int right, int bottom) {
    final out = GrayImage(right - left, bottom - top);
    out.pixels.fillRange(0, out.pixels.length, 255);
    final x0 = math.max(0, left), x1 = math.min(width, right);
    if (x1 <= x0) return out;
    for (var y = math.max(0, top); y < math.min(height, bottom); y++) {
      out.pixels.setRange(
        (y - top) * out.width + x0 - left,
        (y - top) * out.width + x1 - left,
        pixels,
        y * width + x0,
      );
    }
    return out;
  }

  /// Averages pixels when shrinking and interpolates when enlarging.
  GrayImage scaledTo(int newWidth, int newHeight) {
    if (newWidth == width && newHeight == height) return this;
    final across = _Resample(width, newWidth),
        down = _Resample(height, newHeight);
    final rows = Float32List(newWidth * height);
    for (var y = 0; y < height; y++) {
      across.apply(pixels, y * width, 1, rows, y * newWidth, 1);
    }
    final column = Float32List(newHeight);
    final out = GrayImage(newWidth, newHeight);
    for (var x = 0; x < newWidth; x++) {
      down.apply(rows, x, newWidth, column, 0, 1);
      for (var y = 0; y < newHeight; y++) {
        out.pixels[y * newWidth + x] = column[y].round().clamp(0, 255);
      }
    }
    return out;
  }
}

class _Resample {
  _Resample(int from, int to) : starts = Int32List(to + 1) {
    final step = from / to, radius = math.max(1.0, step);
    final index = <int>[], weight = <double>[];
    for (var i = 0; i < to; i++) {
      starts[i] = index.length;
      final centre = (i + 0.5) * step - 0.5;
      var total = 0.0;
      final first = index.length;
      for (var j = (centre - radius).ceil(); j <= (centre + radius); j++) {
        final w = 1 - (j - centre).abs() / radius;
        if (w <= 0) continue;
        index.add(j.clamp(0, from - 1));
        weight.add(w);
        total += w;
      }
      for (var k = first; k < weight.length; k++) {
        weight[k] /= total;
      }
    }
    starts[to] = index.length;
    indexes = Int32List.fromList(index);
    weights = Float32List.fromList(weight);
  }
  final Int32List starts;
  late final Int32List indexes;
  late final Float32List weights;

  void apply(
    List<num> source,
    int offset,
    int stride,
    Float32List target,
    int targetOffset,
    int targetStride,
  ) {
    for (var i = 0; i + 1 < starts.length; i++) {
      var sum = 0.0;
      for (var k = starts[i]; k < starts[i + 1]; k++) {
        sum += source[offset + indexes[k] * stride] * weights[k];
      }
      target[targetOffset + i * targetStride] = sum;
    }
  }
}

/// One recognised character, in the left-to-right order it appears on the
/// page. [start] and [end] are horizontal positions in the line image.
class RecognizedGlyph {
  const RecognizedGlyph(this.text, this.confidence, this.start, this.end);
  final String text;
  final double confidence;
  final double start;
  final double end;
}

/// Reads one line of text with a Tesseract 4 LSTM model ("tessdata_fast"
/// traineddata). This is a Dart implementation of the network's forward pass,
/// so the same offline engine runs on every platform with no native library.
class LineRecognizer {
  LineRecognizer._(this._network, this._labels, this._nullLabel, this._height);

  final _Layer _network;

  /// Text for each network output, or null when it stands for nothing.
  final List<String?> _labels;
  final int _nullLabel;
  final int _height;

  static const _lstm = 17, _unicharset = 21, _recoder = 22;

  factory LineRecognizer.parse(Uint8List traineddata) {
    final data = ByteData.sublistView(traineddata);
    final count = data.getInt32(0, Endian.little);
    if (count <= _recoder || count > 100) {
      throw const FormatException('Not a supported recognition model.');
    }
    final offsets = [
      for (var i = 0; i < count; i++) data.getInt64(4 + 8 * i, Endian.little),
    ];
    Uint8List part(int index) {
      final start = offsets[index];
      if (start < 0) {
        throw const FormatException('The recognition model is incomplete.');
      }
      final end = offsets
          .skip(index + 1)
          .firstWhere((o) => o >= 0, orElse: () => traineddata.length);
      return Uint8List.sublistView(traineddata, start, end);
    }

    final reader = _Reader(part(_lstm));
    final network = _Layer.read(reader);
    reader
      ..text() // network description
      ..int32() // training flags
      ..int32() // training iteration
      ..int32(); // sample iteration
    final nullLabel = reader.int32();

    final characters = _readCharacters(part(_unicharset));
    final recoder = _Reader(part(_recoder));
    final labels = List<String?>.filled(network.outputs, null);
    final entries = recoder.uint32();
    for (var id = 0; id < entries; id++) {
      recoder.int8();
      final length = recoder.int32();
      final codes = [for (var i = 0; i < length; i++) recoder.int32()];
      // Arabic and English give every character a single code.
      if (length == 1 && id < characters.length && codes[0] < labels.length) {
        labels[codes[0]] ??= characters[id];
      }
    }
    if (nullLabel < 0 || nullLabel >= labels.length) {
      throw const FormatException('Not a supported recognition model.');
    }
    labels[nullLabel] = null;
    final input = network.inputHeight;
    if (input < 16 || input > 128) {
      throw const FormatException('Not a supported recognition model.');
    }
    return LineRecognizer._(network, labels, nullLabel, input);
  }

  static List<String> _readCharacters(Uint8List bytes) {
    final lines = const LineSplitter().convert(utf8.decode(bytes));
    final count = int.parse(lines.first.trim());
    return [
      for (final line in lines.skip(1).take(count))
        switch (line.split(' ').first) {
          'NULL' => ' ',
          'Joined' || '|Broken|0|1' => '',
          final text => text,
        },
    ];
  }

  /// Reads [line], a greyscale crop of one text line.
  List<RecognizedGlyph> recognize(GrayImage line) {
    final width = (line.width * _height / line.height).round();
    if (width < 3) return const [];
    final image = line.scaledTo(width, _height);
    final (black, contrast) = _levels(image);
    final input = _Grid(1, _height, width);
    for (var i = 0; i < image.pixels.length; i++) {
      final value = (image.pixels[i] - black) / contrast - 1;
      input.values[i] = _quantize(value * 128);
    }
    final output = _network.forward(input);
    return _decode(output, line.width / output.width);
  }

  /// Dark and light levels, from the local extremes along the middle row.
  static (double, double) _levels(GrayImage image) {
    final low = Int32List(256), high = Int32List(256);
    var lows = 0, highs = 0;
    final row = (image.height ~/ 2) * image.width;
    for (var x = 1; x + 1 < image.width; x++) {
      final a = image.pixels[row + x - 1];
      final b = image.pixels[row + x];
      final c = image.pixels[row + x + 1];
      if ((b < a && b <= c) || (b <= a && b < c)) {
        low[b]++;
        lows++;
      }
      if ((b > a && b >= c) || (b >= a && b > c)) {
        high[b]++;
        highs++;
      }
    }
    double percentile(Int32List counts, int total, double part, double other) {
      if (total == 0) return other;
      var seen = 0;
      for (var i = 0; i < 256; i++) {
        seen += counts[i];
        if (seen >= total * part) return i.toDouble();
      }
      return other;
    }

    final black = percentile(low, lows, 0.25, 0);
    final white = percentile(high, highs, 0.75, 255);
    final contrast = (white - black) / 2;
    return (black, contrast <= 0 ? 1 : contrast);
  }

  List<RecognizedGlyph> _decode(_Grid output, double scale) {
    final classes = output.depth;
    final result = <RecognizedGlyph>[];
    var previous = _nullLabel, start = 0;
    var best = 0.0;
    void close(int end) {
      if (previous == _nullLabel) return;
      final text = _labels[previous];
      if (text == null || text.isEmpty) return;
      result.add(RecognizedGlyph(text, best, start * scale, end * scale));
    }

    for (var t = 0; t < output.width; t++) {
      var label = 0;
      var value = -1.0;
      for (var c = 0; c < classes; c++) {
        final v = output.values[t * classes + c];
        if (v > value) {
          value = v;
          label = c;
        }
      }
      if (label != previous) {
        close(t);
        previous = label;
        start = t;
        best = value;
      } else if (value > best) {
        best = value;
      }
    }
    close(output.width);
    return result;
  }
}

double _quantize(double v) => v.isNaN ? 0 : v.roundToDouble().clamp(-127, 127);

/// Values for a [height] × [width] image with [depth] numbers per position.
class _Grid {
  _Grid(this.depth, this.height, this.width)
    : values = Float32List(depth * height * width);
  final int depth, height, width;
  final Float32List values;
}

class _Reader {
  _Reader(this.bytes) : _data = ByteData.sublistView(bytes);
  final Uint8List bytes;
  final ByteData _data;
  int _at = 0;

  int int8() => _data.getInt8(_at++);
  int uint8() => _data.getUint8(_at++);
  int int32() => _data.getInt32((_at += 4) - 4, Endian.little);
  int uint32() => _data.getUint32((_at += 4) - 4, Endian.little);
  double float64() => _data.getFloat64((_at += 8) - 8, Endian.little);
  String text() {
    final length = uint32();
    final value = latin1.decode(
      Uint8List.sublistView(bytes, _at, _at + length),
    );
    _at += length;
    return value;
  }

  Int8List int8List(int length) =>
      Int8List.sublistView(bytes, _at, _at += length);
}

/// A weight matrix, stored as whole numbers in four-lane rows. The last
/// column of the file's matrix is the bias.
class _Matrix {
  _Matrix.read(_Reader reader) {
    final mode = reader.uint8();
    if (mode & 1 == 0 || mode & 128 == 0) {
      throw const FormatException('Not a supported recognition model.');
    }
    rows = reader.uint32();
    final columns = reader.uint32();
    reader.int8(); // the matrix's fill value
    inputs = columns - 1;
    lanes = (inputs + 3) ~/ 4;
    final raw = reader.int8List(rows * columns);
    final padded = Float32List(rows * lanes * 4);
    bias = Float32List(rows);
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < inputs; c++) {
        padded[r * lanes * 4 + c] = raw[r * columns + c].toDouble();
      }
      bias[r] = raw[r * columns + inputs] * 127.0;
    }
    weights = padded.buffer.asFloat32x4List();
    final count = reader.uint32();
    scales = Float64List(rows);
    for (var i = 0; i < count; i++) {
      final scale = reader.float64() / 127;
      if (i < rows) scales[i] = scale;
    }
  }
  late final int rows, inputs, lanes;
  late final Float32x4List weights;
  late final Float32List bias;
  late final Float64List scales;

  void multiply(Float32x4List input, Float32List out) {
    var w = 0;
    for (var r = 0; r < rows; r++) {
      var sum = Float32x4.zero();
      for (var i = 0; i < lanes; i++) {
        sum += weights[w++] * input[i];
      }
      out[r] = (sum.x + sum.y + sum.z + sum.w + bias[r]) * scales[r];
    }
  }
}

final Float64List _tanhTable = Float64List.fromList([
  for (var i = 0; i < 4096; i++) _tanh(i / 256),
]);
final Float64List _logisticTable = Float64List.fromList([
  for (var i = 0; i < 4096; i++) 1 / (1 + math.exp(-i / 256)),
]);
double _tanh(double x) {
  final e = math.exp(-2 * x);
  return (1 - e) / (1 + e);
}

double _lookUp(Float64List table, double x) {
  final scaled = x * 256;
  if (scaled >= 4095) return 1;
  final index = scaled.toInt();
  final low = table[index];
  return low + (table[index + 1] - low) * (scaled - index);
}

double _fastTanh(double x) =>
    x < 0 ? -_lookUp(_tanhTable, -x) : _lookUp(_tanhTable, x);
double _fastLogistic(double x) =>
    x < 0 ? 1 - _lookUp(_logisticTable, -x) : _lookUp(_logisticTable, x);

sealed class _Layer {
  _Layer(this.inputs, this.outputs);
  final int inputs;
  final int outputs;

  /// The image height the first layer expects.
  int get inputHeight => 0;
  _Grid forward(_Grid input);

  static _Layer read(_Reader reader) {
    if (reader.int8() != 0) {
      throw const FormatException('Not a supported recognition model.');
    }
    final type = reader.text();
    reader
      ..int8() // training state
      ..int8(); // back-propagation
    final flags = reader.int32();
    final inputs = reader.int32(), outputs = reader.int32();
    reader
      ..int32() // weight count
      ..text(); // layer name
    switch (type) {
      case 'Input':
        reader.int32(); // batch
        final height = reader.int32();
        reader
          ..int32() // width
          ..int32() // depth
          ..int32(); // loss
        return _Input(inputs, outputs, height);
      case 'Series' || 'RTLReversed' || 'XYTranspose':
        final layers = [
          for (var n = reader.uint32(); n > 0; n--) _Layer.read(reader),
        ];
        if (flags & 64 != 0 && type == 'Series') {
          for (var n = reader.uint32(); n > 0; n--) {
            reader.int32(); // learning rates
          }
        }
        if (type == 'Series') return _Series(inputs, layers);
        if (flags & 64 != 0) {
          for (var n = reader.uint32(); n > 0; n--) {
            reader.int32();
          }
        }
        return type == 'RTLReversed'
            ? _Reversed(inputs, layers.single)
            : _Transposed(inputs, layers.single);
      case 'Convolve':
        return _Convolve(inputs, reader.int32(), reader.int32());
      case 'Maxpool':
        return _MaxPool(inputs, reader.int32(), reader.int32());
      case 'Tanh' || 'Softmax':
        return _Dense(inputs, outputs, _Matrix.read(reader), type == 'Softmax');
      case 'LSTM' || 'SummLSTM':
        reader.int32(); // total input size
        return _Lstm(inputs, outputs, [
          for (var i = 0; i < 4; i++) _Matrix.read(reader),
        ], summary: type == 'SummLSTM');
      default:
        throw const FormatException('Not a supported recognition model.');
    }
  }
}

class _Input extends _Layer {
  _Input(super.inputs, super.outputs, this.inputHeight);
  @override
  final int inputHeight;
  @override
  _Grid forward(_Grid input) => input;
}

class _Series extends _Layer {
  _Series(int inputs, this.layers) : super(inputs, layers.last.outputs);
  final List<_Layer> layers;
  @override
  int get inputHeight => layers.first.inputHeight;
  @override
  _Grid forward(_Grid input) =>
      layers.fold(input, (grid, layer) => layer.forward(grid));
}

class _Reversed extends _Layer {
  _Reversed(int inputs, this.layer) : super(inputs, layer.outputs);
  final _Layer layer;
  static _Grid _flip(_Grid g) {
    final out = _Grid(g.depth, g.height, g.width);
    for (var y = 0; y < g.height; y++) {
      for (var x = 0; x < g.width; x++) {
        final to = (y * g.width + x) * g.depth;
        final from = (y * g.width + g.width - 1 - x) * g.depth;
        out.values.setRange(to, to + g.depth, g.values, from);
      }
    }
    return out;
  }

  @override
  _Grid forward(_Grid input) => _flip(layer.forward(_flip(input)));
}

class _Transposed extends _Layer {
  _Transposed(int inputs, this.layer) : super(inputs, layer.outputs);
  final _Layer layer;
  static _Grid _turn(_Grid g) {
    final out = _Grid(g.depth, g.width, g.height);
    for (var y = 0; y < g.height; y++) {
      for (var x = 0; x < g.width; x++) {
        final to = (x * g.height + y) * g.depth;
        final from = (y * g.width + x) * g.depth;
        out.values.setRange(to, to + g.depth, g.values, from);
      }
    }
    return out;
  }

  @override
  _Grid forward(_Grid input) => _turn(layer.forward(_turn(input)));
}

class _Convolve extends _Layer {
  _Convolve(int inputs, this.halfX, this.halfY)
    : super(inputs, inputs * (2 * halfX + 1) * (2 * halfY + 1));
  final int halfX, halfY;
  @override
  _Grid forward(_Grid input) {
    final out = _Grid(outputs, input.height, input.width);
    final n = input.depth;
    for (var y = 0; y < input.height; y++) {
      for (var x = 0; x < input.width; x++) {
        var to = (y * input.width + x) * outputs;
        for (var dx = -halfX; dx <= halfX; dx++) {
          for (var dy = -halfY; dy <= halfY; dy++, to += n) {
            final sx = x + dx, sy = y + dy;
            if (sx < 0 || sy < 0 || sx >= input.width || sy >= input.height) {
              continue;
            }
            final from = (sy * input.width + sx) * n;
            for (var i = 0; i < n; i++) {
              out.values[to + i] = input.values[from + i];
            }
          }
        }
      }
    }
    return out;
  }
}

class _MaxPool extends _Layer {
  _MaxPool(int inputs, this.scaleX, this.scaleY) : super(inputs, inputs);
  final int scaleX, scaleY;
  @override
  _Grid forward(_Grid input) {
    final n = input.depth;
    final out = _Grid(n, input.height ~/ scaleY, input.width ~/ scaleX);
    for (var y = 0; y < out.height; y++) {
      for (var x = 0; x < out.width; x++) {
        final to = (y * out.width + x) * n;
        for (var i = 0; i < n; i++) {
          var best = double.negativeInfinity;
          for (var dy = 0; dy < scaleY; dy++) {
            final row = (y * scaleY + dy) * input.width;
            for (var dx = 0; dx < scaleX; dx++) {
              final v = input.values[(row + x * scaleX + dx) * n + i];
              if (v > best) best = v;
            }
          }
          out.values[to + i] = best;
        }
      }
    }
    return out;
  }
}

class _Dense extends _Layer {
  _Dense(super.inputs, super.outputs, this.weights, this.softmax);
  final _Matrix weights;
  final bool softmax;
  @override
  _Grid forward(_Grid input) {
    final out = _Grid(outputs, input.height, input.width);
    final source = Float32List(weights.lanes * 4);
    final lanes = source.buffer.asFloat32x4List();
    final line = Float32List(weights.rows);
    for (var t = 0; t < input.height * input.width; t++) {
      source.setRange(0, inputs, input.values, t * inputs);
      weights.multiply(lanes, line);
      final to = t * outputs;
      if (softmax) {
        var top = line[0];
        for (final v in line) {
          if (v > top) top = v;
        }
        var total = 0.0;
        for (var i = 0; i < outputs; i++) {
          total += out.values[to + i] = math.exp(math.max(line[i] - top, -86));
        }
        for (var i = 0; i < outputs; i++) {
          out.values[to + i] /= total;
        }
      } else {
        for (var i = 0; i < outputs; i++) {
          out.values[to + i] = _quantize(_fastTanh(line[i]) * 127);
        }
      }
    }
    return out;
  }
}

class _Lstm extends _Layer {
  _Lstm(super.inputs, super.outputs, this.gates, {required this.summary});

  /// Cell input, input gate, forget gate and output gate.
  final List<_Matrix> gates;

  /// Keep only the last output of each row.
  final bool summary;

  @override
  _Grid forward(_Grid input) {
    final n = outputs;
    final out = _Grid(n, input.height, summary ? 1 : input.width);
    final source = Float32List(gates[0].lanes * 4);
    final lanes = source.buffer.asFloat32x4List();
    final cell = Float32List(n), entry = Float32List(n);
    final forget = Float32List(n), exit = Float32List(n);
    final state = Float32List(n);
    for (var y = 0; y < input.height; y++) {
      state.fillRange(0, n, 0);
      source.fillRange(0, source.length, 0);
      for (var x = 0; x < input.width; x++) {
        source.setRange(
          0,
          inputs,
          input.values,
          (y * input.width + x) * inputs,
        );
        gates[0].multiply(lanes, cell);
        gates[1].multiply(lanes, entry);
        gates[2].multiply(lanes, forget);
        gates[3].multiply(lanes, exit);
        for (var i = 0; i < n; i++) {
          final s =
              (state[i] * _fastLogistic(forget[i]) +
                      _fastTanh(cell[i]) * _fastLogistic(entry[i]))
                  .clamp(-100.0, 100.0);
          state[i] = s;
          source[inputs + i] = _quantize(
            _fastTanh(s) * _fastLogistic(exit[i]) * 127,
          );
        }
        if (!summary || x == input.width - 1) {
          final to = (y * out.width + (summary ? 0 : x)) * n;
          out.values.setRange(to, to + n, source, inputs);
        }
      }
    }
    return out;
  }
}
