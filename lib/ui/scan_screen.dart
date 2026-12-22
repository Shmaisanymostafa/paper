// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../data/library_repository.dart';
import '../domain/library.dart';
import '../services/document_tools.dart';
import '../services/page_scan.dart';
import '../services/pdf_editing.dart' show PicturePaper;
import '../services/picture_picker.dart';
import 'document_tools_sheet.dart';
import 'mark_editor_dialogs.dart';
import 'strings.dart';

class _ScanPage {
  const _ScanPage(this.key, this.photo, this.corners, this.style, this.result);
  final int key;
  final ScanPhoto photo;
  final PageCorners corners;
  final ScanStyle style;

  /// The finished page picture.
  final Uint8List result;
}

/// Makes a PDF from camera photos or picture files. Each picture can be cut
/// to the paper, straightened and cleaned; everything happens on the device.
class ScanScreen extends StatefulWidget {
  const ScanScreen({
    required this.repository,
    required this.strings,
    this.pictures = const PicturePicker(),
    this.tools,
    super.key,
  });
  final LibraryRepository repository;
  final PaperStrings strings;
  final PicturePicker pictures;
  final DocumentTools? tools;

  static const maxPages = 100;

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  late final _tools = widget.tools ?? DocumentTools(widget.repository);
  List<_ScanPage> _pages = const [];
  int _nextKey = 0;
  PicturePaper _paper = PicturePaper.a4;
  bool _read = true, _busy = false;
  PaperStrings get s => widget.strings;

  @override
  void initState() {
    super.initState();
    unawaited(_recover());
  }

  Future<void> _recover() async {
    try {
      final lost = await widget.pictures.recoverLost();
      if (lost.isNotEmpty && mounted) await _addAll(lost, findPage: true);
    } catch (_) {
      // Nothing to bring back.
    }
  }

  void _show(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _pick(
    Future<List<Uint8List?>> Function() choose, {
    required bool findPage,
    String error = 'scanCameraError',
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    final List<Uint8List?> chosen;
    try {
      chosen = await choose();
    } catch (_) {
      if (mounted) setState(() => _busy = false);
      _show(s[error]);
      return;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (chosen.isNotEmpty) await _addAll(chosen, findPage: findPage);
  }

  Future<void> _addAll(
    List<Uint8List?> pictures, {
    required bool findPage,
  }) async {
    setState(() => _busy = true);
    var failed = 0;
    for (final bytes in pictures) {
      if (!mounted) return;
      if (_pages.length >= ScanScreen.maxPages) {
        _show(s['scanTooMany'].replaceAll('{count}', '${ScanScreen.maxPages}'));
        break;
      }
      try {
        if (bytes == null) throw const LibraryFormatException('Too large.');
        final photo = await _prepare(bytes, findPage);
        // Photos of paper are cleaned; other pictures are kept as they are.
        final style = photo.corners.isFull
            ? ScanStyle.original
            : ScanStyle.clean;
        final result = await _finish(photo.jpeg, photo.corners, style);
        if (!mounted) return;
        setState(
          () => _pages = [
            ..._pages,
            _ScanPage(_nextKey++, photo, photo.corners, style, result),
          ],
        );
      } catch (_) {
        failed++;
      }
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (failed > 0) {
      _show(s['scanPictureErrors'].replaceAll('{count}', '$failed'));
    }
  }

  static Future<ScanPhoto> _prepare(Uint8List bytes, bool findPage) =>
      Isolate.run(() => prepareScanPhoto(bytes, findPage: findPage));

  static Future<Uint8List> _finish(
    Uint8List jpeg,
    PageCorners corners,
    ScanStyle style,
  ) => Isolate.run(() => finishScan(jpeg, corners, style));

  Future<void> _adjust(_ScanPage page) async {
    final change = await Navigator.of(context).push<ScanAdjustment>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ScanAdjustScreen(
          photo: page.photo,
          corners: page.corners,
          style: page.style,
          strings: s,
          severalPages: _pages.length > 1,
        ),
      ),
    );
    if (change == null || !mounted) return;
    setState(() => _busy = true);
    try {
      for (final other in [..._pages]) {
        final edited = other.key == page.key;
        if (!edited && (!change.styleForAll || other.style == change.style)) {
          continue;
        }
        final photo = edited ? change.photo : other.photo;
        final corners = edited ? change.corners : other.corners;
        final result = await _finish(photo.jpeg, corners, change.style);
        if (!mounted) return;
        setState(
          () => _pages = [
            for (final p in _pages)
              p.key == other.key
                  ? _ScanPage(p.key, photo, corners, change.style, result)
                  : p,
          ],
        );
      }
    } catch (_) {
      _show(s['scanPictureErrors'].replaceAll('{count}', '1'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _move(int from, int to) => setState(() {
    final pages = [..._pages];
    pages.insert(to, pages.removeAt(from));
    _pages = pages;
  });

  Future<void> _save() async {
    if (_pages.isEmpty || _busy) return;
    final now = DateTime.now();
    String two(int n) => '$n'.padLeft(2, '0');
    final title = await askNewTitle(
      context,
      strings: s,
      title: s['scanName'].replaceAll(
        '{date}',
        '${now.year}-${two(now.month)}-${two(now.day)} '
            '${two(now.hour)}.${two(now.minute)}',
      ),
      notes: [if (_read) s['searchableDetail']],
    );
    if (title == null || !mounted) return;
    setState(() => _busy = true);
    final pages = _pages;
    try {
      final saved = await showProgress<PaperDocument>(
        context,
        strings: s,
        canStop: _read,
        work: (progress) async {
          var bytes = await _tools.fromPictures([
            for (final page in pages) page.result,
          ], paper: _paper);
          if (_read) {
            final read = await _tools.makeSearchable(
              bytes,
              onProgress: (v) => progress.value = v,
              isCancelled: () => progress.isStopped,
            );
            bytes = read?.bytes ?? bytes;
          }
          return _tools.saveToLibrary(
            bytes,
            title: title,
            pageCount: pages.length,
          );
        },
      );
      if (mounted) Navigator.pop(context, saved);
    } on CancelledException {
      // Stopped by the person; the pages stay here.
    } catch (_) {
      _show(s['scanSaveError']);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmDiscard() async {
    if (_busy) return false;
    if (_pages.isEmpty) return true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s['editDiscardTitle']),
        content: Text(s['markDiscardDetail']),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s['editKeepEditing']),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s['editDiscard']),
          ),
        ],
      ),
    );
    return discard == true;
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop) return;
      if (await _confirmDiscard() && context.mounted) Navigator.pop(context);
    },
    child: Scaffold(
      appBar: AppBar(
        title: Text(s['scanTitle']),
        actions: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 12),
            child: FilledButton(
              key: const ValueKey('scan-save'),
              onPressed: _pages.isEmpty || _busy ? null : _save,
              child: Text(s['scanSave']),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: LinearProgressIndicator(),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (widget.pictures.hasCamera)
                  FilledButton.icon(
                    key: const ValueKey('scan-camera'),
                    onPressed: _busy
                        ? null
                        : () => _pick(
                            () async => [?await widget.pictures.takePhoto()],
                            findPage: true,
                          ),
                    icon: const Icon(Icons.photo_camera_outlined),
                    label: Text(s['scanCamera']),
                  ),
                if (widget.pictures.hasGallery)
                  OutlinedButton.icon(
                    key: const ValueKey('scan-gallery'),
                    onPressed: _busy
                        ? null
                        : () => _pick(
                            widget.pictures.choosePhotos,
                            findPage: true,
                            error: 'markPictureError',
                          ),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: Text(s['scanGallery']),
                  ),
                OutlinedButton.icon(
                  key: const ValueKey('scan-files'),
                  onPressed: _busy
                      ? null
                      : () => _pick(
                          widget.pictures.chooseFiles,
                          findPage: true,
                          error: 'markPictureError',
                        ),
                  icon: const Icon(Icons.folder_open_outlined),
                  label: Text(s['scanFiles']),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_pages.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 48),
                child: Column(
                  children: [
                    Icon(
                      Icons.document_scanner_outlined,
                      size: 48,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(height: 16),
                    Text(s['scanEmpty'], textAlign: TextAlign.center),
                  ],
                ),
              )
            else ...[
              Wrap(
                spacing: 16,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 220,
                    child: DropdownButtonFormField<PicturePaper>(
                      initialValue: _paper,
                      isExpanded: true,
                      decoration: InputDecoration(labelText: s['scanPaper']),
                      items: [
                        for (final (paper, name) in const [
                          (PicturePaper.a4, 'scanPaperA4'),
                          (PicturePaper.letter, 'scanPaperLetter'),
                          (PicturePaper.fit, 'scanPaperFit'),
                        ])
                          DropdownMenuItem(value: paper, child: Text(s[name])),
                      ],
                      onChanged: _busy
                          ? null
                          : (v) => setState(() => _paper = v ?? _paper),
                    ),
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: SwitchListTile(
                      key: const ValueKey('scan-read'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(s['scanRead']),
                      value: _read,
                      onChanged: _busy
                          ? null
                          : (v) => setState(() => _read = v),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              for (final (i, page) in _pages.indexed) _row(i, page),
            ],
          ],
        ),
      ),
    ),
  );

  Widget _row(int index, _ScanPage page) => Card(
    key: ValueKey('scan-page-${page.key}'),
    margin: const EdgeInsets.only(bottom: 8),
    child: Padding(
      padding: const EdgeInsets.all(8),
      child: Row(
        children: [
          Semantics(
            button: true,
            label:
                '${s['scanAdjust']}: ${s['scanPage'].replaceAll('{number}', '${index + 1}')}',
            child: InkWell(
              onTap: _busy ? null : () => _adjust(page),
              child: SizedBox(
                width: 84,
                height: 112,
                child: Image.memory(
                  page.result,
                  fit: BoxFit.contain,
                  cacheWidth: 252,
                  gaplessPlayback: true,
                  excludeFromSemantics: true,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s['scanPage'].replaceAll('{number}', '${index + 1}')),
                Text(
                  s[_styleName(page.style)],
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                Wrap(
                  children: [
                    IconButton(
                      key: ValueKey('scan-adjust-${page.key}'),
                      tooltip: s['scanAdjust'],
                      onPressed: _busy ? null : () => _adjust(page),
                      icon: const Icon(Icons.crop_rotate),
                    ),
                    IconButton(
                      tooltip: s['scanMoveUp'],
                      onPressed: _busy || index == 0
                          ? null
                          : () => _move(index, index - 1),
                      icon: const Icon(Icons.arrow_upward),
                    ),
                    IconButton(
                      tooltip: s['scanMoveDown'],
                      onPressed: _busy || index == _pages.length - 1
                          ? null
                          : () => _move(index, index + 1),
                      icon: const Icon(Icons.arrow_downward),
                    ),
                    IconButton(
                      tooltip: s['scanRemove'],
                      onPressed: _busy
                          ? null
                          : () => setState(
                              () => _pages = [
                                for (final p in _pages)
                                  if (p.key != page.key) p,
                              ],
                            ),
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

String _styleName(ScanStyle style) => switch (style) {
  ScanStyle.original => 'scanOriginal',
  ScanStyle.clean => 'scanClean',
  ScanStyle.blackAndWhite => 'scanBlackWhite',
};

typedef ScanAdjustment = ({
  ScanPhoto photo,
  PageCorners corners,
  ScanStyle style,
  bool styleForAll,
});

/// Drag the four corners onto the paper, turn the picture, choose its look.
class ScanAdjustScreen extends StatefulWidget {
  const ScanAdjustScreen({
    required this.photo,
    required this.corners,
    required this.style,
    required this.strings,
    this.severalPages = false,
    super.key,
  });
  final ScanPhoto photo;
  final PageCorners corners;
  final ScanStyle style;
  final PaperStrings strings;
  final bool severalPages;

  @override
  State<ScanAdjustScreen> createState() => _ScanAdjustScreenState();
}

class _ScanAdjustScreenState extends State<ScanAdjustScreen> {
  late ScanPhoto _photo = widget.photo;
  late PageCorners _corners = widget.corners;
  late ScanStyle _style = widget.style;
  bool _all = false, _turning = false;
  PaperStrings get s => widget.strings;

  Future<void> _turn() async {
    if (_turning) return;
    setState(() => _turning = true);
    try {
      final corners = _corners;
      final turned = await _turned(_photo);
      if (mounted) {
        setState(() {
          _photo = turned;
          _corners = corners.turned();
        });
      }
    } finally {
      if (mounted) setState(() => _turning = false);
    }
  }

  static Future<ScanPhoto> _turned(ScanPhoto photo) =>
      Isolate.run(() => turnScan(photo));

  void _drag(int corner, double dx, double dy) {
    final v = _corners.values;
    final next = _corners.moved(
      corner,
      v[corner * 2] + dx,
      v[corner * 2 + 1] + dy,
    );
    if (next.isConvex) setState(() => _corners = next);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(s['scanAdjustTitle']),
      actions: [
        Padding(
          padding: const EdgeInsetsDirectional.only(end: 12),
          child: FilledButton(
            key: const ValueKey('scan-adjust-done'),
            onPressed: _turning
                ? null
                : () => Navigator.pop<ScanAdjustment>(context, (
                    photo: _photo,
                    corners: _corners,
                    style: _style,
                    styleForAll: _all,
                  )),
            child: Text(s['markApply']),
          ),
        ),
      ],
    ),
    body: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              s['scanAdjustHint'],
              style: Theme.of(context).textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ),
          Expanded(child: _picture()),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: _turning
                    ? null
                    : () => setState(() => _corners = PageCorners.full),
                icon: const Icon(Icons.crop_free),
                label: Text(s['scanWhole']),
              ),
              TextButton.icon(
                onPressed: _turning ? null : _turn,
                icon: const Icon(Icons.rotate_right),
                label: Text(s['scanTurn']),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final style in ScanStyle.values)
                  ChoiceChip(
                    key: ValueKey('scan-style-${style.name}'),
                    label: Text(s[_styleName(style)]),
                    selected: _style == style,
                    onSelected: (_) => setState(() => _style = style),
                  ),
              ],
            ),
          ),
          if (widget.severalPages)
            CheckboxListTile(
              title: Text(s['scanAllStyle']),
              value: _all,
              onChanged: (v) => setState(() => _all = v ?? false),
            ),
        ],
      ),
    ),
  );

  Widget _picture() => LayoutBuilder(
    builder: (context, constraints) {
      const edge = 24.0;
      final scale = math.min(
        (constraints.maxWidth - edge * 2) / _photo.width,
        (constraints.maxHeight - edge * 2) / _photo.height,
      );
      if (scale <= 0) return const SizedBox.shrink();
      final w = _photo.width * scale, h = _photo.height * scale;
      final v = _corners.values;
      return Center(
        child: SizedBox(
          width: w + edge * 2,
          height: h + edge * 2,
          child: Stack(
            children: [
              Positioned(
                left: edge,
                top: edge,
                width: w,
                height: h,
                child: Image.memory(
                  _photo.jpeg,
                  fit: BoxFit.fill,
                  gaplessPlayback: true,
                  excludeFromSemantics: true,
                ),
              ),
              Positioned(
                left: edge,
                top: edge,
                width: w,
                height: h,
                child: CustomPaint(painter: _CornerPainter(_corners)),
              ),
              if (_turning) const Center(child: CircularProgressIndicator()),
              for (var i = 0; i < 4; i++)
                Positioned(
                  left: v[i * 2] * w,
                  top: v[i * 2 + 1] * h,
                  width: edge * 2,
                  height: edge * 2,
                  child: Semantics(
                    label: s['scanCorner'].replaceAll('{number}', '${i + 1}'),
                    child: GestureDetector(
                      key: ValueKey('scan-corner-$i'),
                      behavior: HitTestBehavior.opaque,
                      onPanUpdate: _turning
                          ? null
                          : (d) => _drag(i, d.delta.dx / w, d.delta.dy / h),
                      child: Center(
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: const Color(0xCC047283),
                            border: Border.all(color: Colors.white, width: 2),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _CornerPainter extends CustomPainter {
  const _CornerPainter(this.corners);
  final PageCorners corners;

  @override
  void paint(Canvas canvas, Size size) {
    final v = corners.values;
    final path = Path()
      ..addPolygon([
        for (var i = 0; i < 8; i += 2)
          Offset(v[i] * size.width, v[i + 1] * size.height),
      ], true);
    canvas
      ..drawPath(
        Path.combine(
          PathOperation.difference,
          Path()..addRect(Offset.zero & size),
          path,
        ),
        Paint()..color = const Color(0x66000000),
      )
      ..drawPath(
        path,
        Paint()
          ..color = const Color(0xFF17B0B5)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
  }

  @override
  bool shouldRepaint(_CornerPainter old) => old.corners != corners;
}
