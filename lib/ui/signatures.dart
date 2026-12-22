// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../data/signature_store.dart';
import '../domain/library.dart';
import '../domain/page_marks.dart';
import '../services/page_scan.dart';
import '../services/picture_picker.dart';
import 'ink_drawing.dart' show simplifyStroke;
import 'strings.dart';

/// Shows a signature at any size.
class SignatureView extends StatelessWidget {
  const SignatureView(this.signature, {super.key});
  final Signature signature;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: signature.aspectRatio,
    child: signature.image == null
        ? CustomPaint(painter: _StrokesPainter(signature))
        : Image.memory(
            signature.image!,
            fit: BoxFit.fill,
            gaplessPlayback: true,
            excludeFromSemantics: true,
          ),
  );
}

class _StrokesPainter extends CustomPainter {
  const _StrokesPainter(this.signature);
  final Signature signature;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Color(0xFF000000 | signature.color)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = size.width * signature.weight;
    for (final s in signature.strokes) {
      final path = Path()..moveTo(s[0] * size.width, s[1] * size.height);
      for (var i = 2; i < s.length; i += 2) {
        path.lineTo(s[i] * size.width, s[i + 1] * size.height);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_StrokesPainter old) => old.signature != signature;
}

/// Makes a signature from strokes drawn in a pad, cropped to the drawing.
Signature signatureFromStrokes(
  List<List<Offset>> strokes, {
  required String id,
  required int color,
  double penWidth = 3.5,
}) {
  final points = strokes.expand((s) => s);
  var left = double.infinity, top = double.infinity;
  var right = double.negativeInfinity, bottom = double.negativeInfinity;
  for (final p in points) {
    left = math.min(left, p.dx);
    right = math.max(right, p.dx);
    top = math.min(top, p.dy);
    bottom = math.max(bottom, p.dy);
  }
  if (!left.isFinite || (right - left < 12 && bottom - top < 12)) {
    throw const LibraryFormatException('No signature was drawn.');
  }
  // Room for the pen, and for a straight line to keep a usable box.
  final padding = penWidth;
  left -= padding;
  right += padding;
  top -= padding;
  bottom += padding;
  final width = math.max(right - left, (bottom - top) / 4);
  final height = math.max(bottom - top, width / 8);
  final dx = left - (width - (right - left)) / 2;
  final dy = top - (height - (bottom - top)) / 2;
  return Signature(
    id: id,
    aspectRatio: width / height,
    color: color,
    weight: math.min(0.2, penWidth / width),
    strokes: [
      for (final stroke in strokes)
        if (stroke.length > 1)
          [
            for (final p in simplifyStroke(stroke, maxPoints: 1000)) ...[
              ((p.dx - dx) / width).clamp(0.0, 1.0),
              ((p.dy - dy) / height).clamp(0.0, 1.0),
            ],
          ],
    ],
  );
}

/// Choose a saved signature or make a new one. Null when nothing is chosen.
Future<Signature?> chooseSignature(
  BuildContext context, {
  required SignatureStore store,
  required PaperStrings strings,
  PicturePicker pictures = const PicturePicker(),
}) => showDialog<Signature>(
  context: context,
  builder: (_) =>
      _SignatureDialog(store: store, s: strings, pictures: pictures),
);

class _SignatureDialog extends StatefulWidget {
  const _SignatureDialog({
    required this.store,
    required this.s,
    required this.pictures,
  });
  final SignatureStore store;
  final PaperStrings s;
  final PicturePicker pictures;

  @override
  State<_SignatureDialog> createState() => _SignatureDialogState();
}

class _SignatureDialogState extends State<_SignatureDialog> {
  List<Signature>? _signatures;
  bool _busy = false;
  String? _error;
  PaperStrings get s => widget.s;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    List<Signature> found = [];
    try {
      found = await widget.store.load();
    } catch (_) {
      _error = s['storageError'];
    }
    if (mounted) setState(() => _signatures = found);
  }

  Future<void> _keep(Signature signature) async {
    try {
      await widget.store.add(signature);
      if (mounted) Navigator.pop(context, signature);
    } catch (_) {
      if (mounted) setState(() => _error = s['signSaveError']);
    }
  }

  bool _hasRoom() {
    if ((_signatures?.length ?? 0) < SignatureStore.maxSignatures) return true;
    setState(() => _error = s['signFull']);
    return false;
  }

  Future<void> _draw() async {
    if (!_hasRoom()) return;
    final signature = await showDialog<Signature>(
      context: context,
      builder: (_) => _DrawDialog(s: s),
    );
    if (signature != null && mounted) await _keep(signature);
  }

  Future<void> _photo({required bool camera}) async {
    if (_busy || !_hasRoom()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final Uint8List? bytes;
      if (camera) {
        bytes = await widget.pictures.takePhoto();
        if (bytes == null) return;
      } else {
        final chosen = widget.pictures.hasGallery
            ? await widget.pictures.choosePhotos(multiple: false)
            : await widget.pictures.chooseFiles(multiple: false);
        if (chosen.isEmpty) return;
        bytes = chosen.first;
      }
      if (bytes == null) throw const LibraryFormatException('Too large.');
      final (png, ratio) = await _lift(bytes);
      if (!mounted) return;
      await _keep(
        Signature(id: SignatureStore.newId(), aspectRatio: ratio, image: png),
      );
    } catch (_) {
      if (mounted) setState(() => _error = s['signPhotoError']);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static Future<(Uint8List, double)> _lift(Uint8List bytes) =>
      Isolate.run(() => signatureFromPhoto(bytes));

  Future<void> _delete(Signature signature) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s['signDelete']),
        content: Text(s['signDeleteDetail']),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s['cancel']),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s['delete']),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final left = await widget.store.remove(signature.id);
      if (mounted) {
        setState(() {
          _signatures = left;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = s['storageError']);
    }
  }

  @override
  Widget build(BuildContext context) {
    final signatures = _signatures;
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(s['signTitle']),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(s['signPrivate'], style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              if (_busy || signatures == null) const LinearProgressIndicator(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              if (signatures != null && signatures.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(s['signEmpty'], textAlign: TextAlign.center),
                ),
              for (final (i, signature)
                  in (signatures ?? const <Signature>[]).indexed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          button: true,
                          label: s['signItem'].replaceAll(
                            '{number}',
                            '${i + 1}',
                          ),
                          child: Material(
                            color: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: BorderSide(
                                color: theme.colorScheme.outlineVariant,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              key: ValueKey('signature-${signature.id}'),
                              onTap: _busy
                                  ? null
                                  : () => Navigator.pop(context, signature),
                              child: SizedBox(
                                height: 72,
                                child: Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Center(
                                    child: SignatureView(signature),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: s['signDelete'],
                        onPressed: _busy ? null : () => _delete(signature),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('signature-draw'),
                    onPressed: _busy || signatures == null ? null : _draw,
                    icon: const Icon(Icons.draw_outlined),
                    label: Text(s['signDraw']),
                  ),
                  if (widget.pictures.hasCamera)
                    OutlinedButton.icon(
                      onPressed: _busy || signatures == null
                          ? null
                          : () => _photo(camera: true),
                      icon: const Icon(Icons.photo_camera_outlined),
                      label: Text(s['signCamera']),
                    ),
                  OutlinedButton.icon(
                    onPressed: _busy || signatures == null
                        ? null
                        : () => _photo(camera: false),
                    icon: const Icon(Icons.image_outlined),
                    label: Text(s['signPhoto']),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s['cancel']),
        ),
      ],
    );
  }
}

class _DrawDialog extends StatefulWidget {
  const _DrawDialog({required this.s});
  final PaperStrings s;

  @override
  State<_DrawDialog> createState() => _DrawDialogState();
}

class _DrawDialogState extends State<_DrawDialog> {
  static const _colors = [0x1B2A6B, 0x000000, 0xB3261E];
  static const _names = ['colorBlue', 'colorInk', 'colorRed'];
  final _strokes = <List<Offset>>[];
  int _color = _colors.first;
  int? _pointer;

  void _use() {
    try {
      Navigator.pop(
        context,
        signatureFromStrokes(
          _strokes,
          id: SignatureStore.newId(),
          color: _color,
        ),
      );
    } on LibraryFormatException {
      setState(_strokes.clear);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    return AlertDialog(
      title: Text(s['signDrawTitle']),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              label: s['signDrawArea'],
              child: Container(
                key: const ValueKey('signature-pad'),
                height: 200,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
                // Claims the drag, so the dialog behind does not scroll.
                child: GestureDetector(
                  onPanUpdate: (_) {},
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (e) {
                      if (_pointer != null || _strokes.length >= 200) return;
                      _pointer = e.pointer;
                      setState(() => _strokes.add([e.localPosition]));
                    },
                    onPointerMove: (e) {
                      if (e.pointer == _pointer) {
                        setState(() => _strokes.last.add(e.localPosition));
                      }
                    },
                    onPointerUp: (e) {
                      if (e.pointer == _pointer) _pointer = null;
                    },
                    onPointerCancel: (e) {
                      if (e.pointer == _pointer) _pointer = null;
                    },
                    child: CustomPaint(
                      painter: _PadPainter(_strokes, _color),
                      size: Size.infinite,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                for (final (i, color) in _colors.indexed)
                  Semantics(
                    button: true,
                    selected: color == _color,
                    label: s[_names[i]],
                    child: InkResponse(
                      radius: 24,
                      onTap: () => setState(() => _color = color),
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: CircleAvatar(
                          radius: 16,
                          backgroundColor: color == _color
                              ? Theme.of(context).colorScheme.primary
                              : Colors.transparent,
                          child: CircleAvatar(
                            radius: 12,
                            backgroundColor: Color(0xFF000000 | color),
                          ),
                        ),
                      ),
                    ),
                  ),
                const Spacer(),
                TextButton(
                  onPressed: _strokes.isEmpty
                      ? null
                      : () => setState(_strokes.clear),
                  child: Text(s['signClear']),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s['cancel']),
        ),
        FilledButton(
          key: const ValueKey('signature-use'),
          onPressed: _strokes.isEmpty ? null : _use,
          child: Text(s['signUse']),
        ),
      ],
    );
  }
}

class _PadPainter extends CustomPainter {
  _PadPainter(this.strokes, this.color)
    : count = strokes.fold(0, (n, s) => n + s.length);
  final List<List<Offset>> strokes;
  final int color, count;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawLine(
      Offset(24, size.height * 0.75),
      Offset(size.width - 24, size.height * 0.75),
      Paint()..color = const Color(0xFFD0D5DD),
    );
    final paint = Paint()
      ..color = Color(0xFF000000 | color)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 3.5;
    for (final stroke in strokes) {
      if (stroke.length > 1) {
        canvas.drawPath(Path()..addPolygon(stroke, false), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_PadPainter old) =>
      old.count != count || old.color != color;
}
