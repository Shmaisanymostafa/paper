// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../domain/line_focus.dart';
import '../domain/page_marks.dart';
import '../services/page_lines.dart';
import 'strings.dart';

/// Covers the pages with a dark layer that leaves only the line being read
/// clear, and moves that line with taps, scrolling and the keyboard.
class LineFocusLayer extends StatefulWidget {
  const LineFocusLayer({
    required this.controller,
    required this.strings,
    required this.dimness,
    required this.lineCount,
    required this.rtl,
    required this.hasSelection,
    required this.onMiddleTap,
    required this.onStep,
    required this.onSettings,
    required this.onClose,
    this.topInset = 0,
    this.findLines = findPageLines,
    super.key,
  });

  /// Must already be attached to a ready viewer of the same size as this.
  final PdfViewerController controller;
  final PaperStrings strings;
  final double dimness;
  final int lineCount;

  /// The order of columns on scanned pages, whose language is unknown.
  final bool rtl;

  /// A tap clears selected text first, as it does without line focus.
  final bool Function() hasSelection;
  final VoidCallback onMiddleTap, onStep, onClose;
  final void Function({double? dimness, int? lineCount}) onSettings;

  /// Space the reading controls take while they are showing.
  final double topInset;
  final Future<PageLines> Function(PdfPage page, {required bool rtl}) findLines;

  /// Taps above the first part of the screen go back a line, and taps below
  /// the second go on. The thumb rests low on a phone.
  static const previousPart = 0.3, nextPart = 0.6;

  @override
  State<LineFocusLayer> createState() => LineFocusLayerState();
}

typedef _Band = ({Rect rect, double slope});

class LineFocusLayerState extends State<LineFocusLayer>
    with SingleTickerProviderStateMixin {
  final _loading = <int, Future<PageLines>>{};
  final _pages = <int, PageLines>{};
  late final _move = AnimationController(
    vsync: this,
    duration: _stepTime,
    value: 1,
  );
  static const _stepTime = Duration(milliseconds: 180);

  int? _page;
  int _index = 0;
  // Where the band moves from, while it is moving.
  _Band? _from;
  // Set by hand on pages without lines; in points from the top of the page.
  double? _handTop;
  double _lastX = 0, _lastY = 0, _lastZoom = 0;
  // Counts the scrolls this layer starts; other scrolling picks a new line.
  int _scrolls = 0;
  bool _scrolling = false;
  DateTime? _userMovedAt;
  Future<void> _steps = Future.value();
  int? _pointer;
  Offset _pointerStart = Offset.zero;
  DateTime _pointerTime = DateTime(0);
  bool _hint = true, _settingsOpen = false;
  double? _draftDimness;

  PdfViewerController get _view => widget.controller;
  PaperStrings get s => widget.strings;

  @override
  void initState() {
    super.initState();
    _remember();
    _view.addListener(_moved);
    WidgetsBinding.instance.addPostFrameCallback((_) => _pick());
  }

  @override
  void dispose() {
    _view.removeListener(_moved);
    _move.dispose();
    super.dispose();
  }

  void _remember() {
    if (!_view.isReady) return;
    _lastX = _view.value.xZoomed;
    _lastY = _view.value.yZoomed;
    _lastZoom = _view.value.zoom;
  }

  void _moved() {
    // The viewer can move the page while it is being laid out.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _moved());
      return;
    }
    if (!mounted || !_view.isReady) return;
    final zoomed = (_view.value.zoom - _lastZoom).abs() > 1e-6;
    final scrolled =
        (_view.value.yZoomed - _lastY).abs() > 0.5 ||
        (_view.value.xZoomed - _lastX).abs() > 0.5;
    if (!zoomed && !scrolled) return;
    _remember();
    if (_scrolling) return;
    if (!zoomed) _userMovedAt = DateTime.now();
    // Zooming keeps the line while it is still on the screen.
    final band = _target;
    if (zoomed && band != null && band.rect.overlaps(_view.visibleRect)) return;
    _pick();
  }

  ({double start, double end}) get _range {
    final margin = _view.params.boundaryMargin ?? EdgeInsets.zero;
    return (
      start: -margin.top,
      end: _view.documentSize.height + margin.bottom - _view.visibleRect.height,
    );
  }

  Future<PageLines> _load(int page) => _loading.putIfAbsent(page, () async {
    final source = _view.pages[page - 1];
    PageLines lines;
    try {
      lines = await widget.findLines(source, rtl: widget.rtl);
    } catch (_) {
      // The page can still be read with a band moved by hand.
      lines = PageLines.steps(source.width, source.height);
    }
    _pages[page] = lines;
    return lines;
  });

  bool _exists(int page) =>
      _view.isReady && page >= 1 && page <= _view.layout.pageLayouts.length;

  /// A box on a page, in document units.
  Rect _inDocument(int page, PageBox box) {
    final at = _view.layout.pageLayouts[page - 1];
    final scale = at.width / _pages[page]!.width;
    return Rect.fromLTWH(
      at.left + box.left * scale,
      at.top + box.top * scale,
      box.width * scale,
      box.height * scale,
    );
  }

  /// Where the band belongs now, in document units.
  _Band? get _target {
    final page = _page;
    if (page == null || !_exists(page)) return null;
    final lines = _pages[page]!;
    if (lines.lines.isEmpty) return null;
    var area = lines.clearArea(_index, widget.lineCount);
    final hand = _handTop;
    if (hand != null) area = area.moved(0, hand - area.top);
    return (rect: _inDocument(page, area), slope: lines.slope);
  }

  _Band? get _shown {
    final to = _target, from = _from;
    if (to == null || from == null || _move.isCompleted) return to;
    final t = Curves.easeOutCubic.transform(_move.value);
    return (
      rect: Rect.lerp(from.rect, to.rect, t)!,
      slope: from.slope + (to.slope - from.slope) * t,
    );
  }

  void _set(int page, int index) {
    if (page == _page && index == _index && _handTop == null) return;
    final from = _shown;
    setState(() {
      _page = page;
      _index = index;
      _handTop = null;
      _from = from;
    });
    if (from == null || MediaQuery.disableAnimationsOf(context)) {
      _move.value = 1;
    } else {
      unawaited(_move.forward(from: 0));
    }
    // Ready before the next step needs them.
    unawaited(_prepare(page, 1));
    unawaited(_prepare(page, -1));
  }

  Future<void> _prepare(int page, int direction) async {
    // Up to the next page that is not blank, but no further than a few.
    for (var i = 1; i <= 3; i++) {
      final next = page + direction * i;
      if (!mounted || !_exists(next)) return;
      if ((await _load(next)).lines.isNotEmpty) return;
    }
  }

  /// Chooses the line that suits the scroll position.
  void _pick() {
    if (!mounted || !_view.isReady) return;
    final view = _view.visibleRect, range = _range;
    final position = focusPosition(
      top: view.top,
      start: range.start,
      end: range.end,
      screen: view.height,
    );
    final layouts = _view.layout.pageLayouts;
    final lines = <({PageBox box, int id})>[];
    final places = <(int, int)>[];
    for (var i = 0; i < layouts.length; i++) {
      if (!layouts[i].overlaps(view)) continue;
      final page = i + 1, found = _pages[page];
      if (found == null) {
        final scrolls = _scrolls;
        unawaited(
          _load(page).then((_) {
            if (scrolls == _scrolls && !_scrolling) _pick();
          }),
        );
        continue;
      }
      for (var index = 0; index < found.lines.length; index++) {
        final box = _inDocument(page, found.lines[index].box);
        // When zoomed in, a column out of sight is not being read.
        if (box.right < view.left || box.left > view.right) continue;
        lines.add((
          box: PageBox(box.left, box.top, box.width, box.height),
          id: places.length,
        ));
        places.add((page, index));
      }
    }
    final current = _target?.rect;
    final best = lineAt(
      lines,
      position: position,
      near: current == null
          ? null
          : PageBox(current.left, current.top, current.width, current.height),
    );
    if (best != null) {
      _set(places[best].$1, places[best].$2);
      return;
    }
    // On a blank page, steps continue from that page.
    final blank = layouts.indexWhere(
      (l) => l.top <= position && l.bottom >= position,
    );
    if (blank >= 0 && (_pages[blank + 1]?.lines.isEmpty ?? false)) {
      _set(blank + 1, 0);
    }
  }

  /// Moves to the next or previous line and scrolls it into place.
  void step({required bool forward}) {
    _steps = _steps.then((_) async {
      if (!mounted || !_view.isReady) return;
      if (_page == null) return _pick();
      var page = _page!, index = _index + (forward ? 1 : -1);
      final hand = _handTop;
      if (hand != null) {
        // Continue from where the band was put.
        final box = _pages[page]!.lines[_index].clear;
        index = _index + ((hand - box.top) / box.height).round();
        index += forward ? 1 : -1;
      }
      while (index < 0 || index >= _pages[page]!.lines.length) {
        page += forward ? 1 : -1;
        if (!_exists(page)) return;
        final lines = await _load(page);
        if (!mounted || !_view.isReady) return;
        // Blank pages have no lines, so this passes them.
        index = forward ? 0 : lines.lines.length - 1;
      }
      widget.onStep();
      _set(page, index);
      if (_hint) setState(() => _hint = false);
      _scrollToBand();
    });
  }

  /// Puts the band on the text at [area] of a page, such as a search result.
  Future<void> showAt(int page, PdfRect area) async {
    if (!_exists(page)) return;
    final lines = await _load(page);
    if (!_exists(page) || !mounted) return;
    final box = area.toRect(page: _view.pages[page - 1]);
    final best = lineAt([
      for (final (i, line) in lines.lines.indexed)
        if (line.clear.left <= box.center.dx &&
            line.clear.right >= box.center.dx)
          (box: line.box, id: i),
    ], position: box.center.dy);
    if (best == null) return;
    _set(page, best);
    _scrollToBand();
  }

  /// Zooms with [zoom] and brings the line back, so it is not lost.
  Future<void> zoomAroundLine(Future<void> Function() zoom) async {
    final scroll = ++_scrolls;
    _scrolling = true;
    await zoom();
    if (!mounted || scroll != _scrolls) return;
    _scrolling = false;
    _remember();
    if (_page != null && _handTop == null) _scrollToBand();
  }

  /// Goes to the first line of a page, or the first one below [from], which is
  /// in document units. Returns false when the page is blank.
  Future<bool> showPage(int page, {double? from}) async {
    if (!_exists(page)) return false;
    final lines = await _load(page);
    if (!mounted || !_exists(page) || lines.lines.isEmpty) return false;
    final index = from == null
        ? 0
        : lines.lines.indexWhere(
            (line) => _inDocument(page, line.box).center.dy >= from,
          );
    _set(page, index < 0 ? 0 : index);
    _scrollToBand();
    return true;
  }

  void _scrollToBand() {
    final page = _page!;
    final line = _inDocument(page, _pages[page]!.lines[_index].box);
    final view = _view.visibleRect, range = _range;
    final top = scrollForFocus(
      position: line.center.dy,
      start: range.start,
      end: range.end,
      screen: view.height,
    );
    // Sideways only as far as needed, when zoomed in.
    final space = 12 / _view.currentZoom;
    var left = view.left;
    if (line.width + 2 * space > view.width) {
      // Too wide to fit: show where the line begins.
      final fromRight =
          Directionality.of(context) == TextDirection.rtl || widget.rtl;
      left = fromRight ? line.right + space - view.width : line.left - space;
    } else if (line.left - space < left) {
      left = line.left - space;
    } else if (line.right + space > view.right) {
      left = line.right + space - view.width;
    }
    final to = _view.value.clone()
      ..x = -left
      ..y = -top;
    final scroll = ++_scrolls;
    _scrolling = true;
    unawaited(
      _view
          .goTo(
            _view.calcMatrixForClampedToNearestBoundary(
              to,
              viewSize: _view.viewSize,
            ),
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : _stepTime,
          )
          .whenComplete(() {
            if (scroll != _scrolls || !mounted) return;
            _scrolling = false;
            _remember();
          }),
    );
  }

  void _pointerDown(PointerDownEvent event) {
    final movedAt = _userMovedAt;
    // A touch that stops a gliding page, a second finger and the other mouse
    // buttons are not taps.
    if (_pointer != null ||
        widget.hasSelection() ||
        (event.kind == PointerDeviceKind.mouse &&
            event.buttons != kPrimaryButton) ||
        (movedAt != null &&
            DateTime.now().difference(movedAt) <
                const Duration(milliseconds: 100))) {
      _pointer = -1;
      return;
    }
    _pointer = event.pointer;
    _pointerStart = event.localPosition;
    _pointerTime = DateTime.now();
  }

  void _pointerMove(PointerMoveEvent event) {
    if (_pointer != event.pointer ||
        (event.localPosition - _pointerStart).distance <= kTouchSlop) {
      return;
    }
    _pointer = -1;
    // The finger takes over from a scroll this layer started.
    _scrolls++;
    _scrolling = false;
  }

  // Taps act as soon as the finger lifts. The viewer would first wait to see
  // whether a second tap follows, and quick reading taps would be lost.
  void _pointerUp(PointerUpEvent event) {
    final tapped =
        _pointer == event.pointer &&
        DateTime.now().difference(_pointerTime) <
            const Duration(milliseconds: 400);
    _pointer = null;
    if (!tapped) return;
    final height = context.size?.height ?? 0;
    final at = _pointerStart.dy;
    if (at < height * LineFocusLayer.previousPart) {
      step(forward: false);
    } else if (at > height * LineFocusLayer.nextPart) {
      step(forward: true);
    } else {
      widget.onMiddleTap();
    }
  }

  void _dragBand(double delta) {
    final page = _page;
    if (page == null) return;
    final lines = _pages[page]!;
    final scale = _view.layout.pageLayouts[page - 1].width / lines.width;
    final band = lines.clearArea(_index, widget.lineCount);
    final top = (_handTop ?? band.top) + delta / _view.currentZoom / scale;
    setState(() {
      _handTop = top.clamp(0.0, lines.height - band.height);
      _hint = false;
    });
    _move.value = 1;
  }

  /// A band for the moment before the first lines are found, and for blank
  /// pages.
  _Band get _waitingBand {
    final view = _view.visibleRect;
    return (
      rect: Rect.fromCenter(
        center: view.center,
        width: view.width,
        height: 32 / _view.currentZoom,
      ),
      slope: 0,
    );
  }

  _Band _onScreen(_Band band) {
    final view = _view.visibleRect, zoom = _view.currentZoom;
    return (
      rect: Rect.fromLTRB(
        (band.rect.left - view.left) * zoom,
        (band.rect.top - view.top) * zoom,
        (band.rect.right - view.left) * zoom,
        (band.rect.bottom - view.top) * zoom,
      ),
      slope: band.slope,
    );
  }

  @override
  Widget build(BuildContext context) {
    final dimness = _draftDimness ?? widget.dimness;
    final plain = _page != null && (_pages[_page]?.plain ?? false);
    return Stack(
      fit: StackFit.expand,
      children: [
        Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _pointerDown,
          onPointerMove: _pointerMove,
          onPointerUp: _pointerUp,
          onPointerCancel: (_) => _pointer = null,
          child: IgnorePointer(
            child: ClipRect(
              child: CustomPaint(
                painter: LineFocusPainter(
                  band: () =>
                      _view.isReady ? _onScreen(_shown ?? _waitingBand) : null,
                  dimness: dimness,
                  repaint: Listenable.merge([_view, _move]),
                ),
              ),
            ),
          ),
        ),
        if (plain)
          ListenableBuilder(
            listenable: Listenable.merge([_view, _move]),
            builder: (context, child) {
              final band = _view.isReady ? _shown : null;
              if (band == null) return const SizedBox.shrink();
              final rect = _onScreen(band).rect;
              final height = rect.height < 48 ? 48.0 : rect.height;
              return Stack(
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    top: rect.center.dy - height / 2,
                    height: height,
                    child: child!,
                  ),
                ],
              );
            },
            child: GestureDetector(
              key: const ValueKey('line-focus-band'),
              behavior: HitTestBehavior.opaque,
              onTap: widget.onMiddleTap,
              onVerticalDragUpdate: (details) => _dragBand(details.delta.dy),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(end: 4),
                  child: Material(
                    elevation: 2,
                    shape: const CircleBorder(),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.unfold_more,
                        size: 20,
                        semanticLabel: s['lineFocusMoveBand'],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        AnimatedPositionedDirectional(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          top: widget.topInset + 8,
          start: 8,
          end: 8,
          child: SafeArea(
            top: false,
            bottom: false,
            child: _controls(context, dimness, plain),
          ),
        ),
      ],
    );
  }

  Widget _controls(BuildContext context, double dimness, bool plain) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          Material(
            elevation: 2,
            borderRadius: BorderRadius.circular(24),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: s['lineFocusClose'],
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close),
                ),
                IconButton(
                  tooltip: s['lineFocusSettings'],
                  isSelected: _settingsOpen,
                  onPressed: () =>
                      setState(() => _settingsOpen = !_settingsOpen),
                  icon: const Icon(Icons.tune),
                ),
              ],
            ),
          ),
          if (_hint && !_settingsOpen) ...[
            const SizedBox(width: 8),
            Flexible(
              child: IgnorePointer(
                child: Material(
                  elevation: 2,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Text(
                      s[plain ? 'lineFocusPlainHint' : 'lineFocusHint'],
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
      if (_settingsOpen)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Material(
              elevation: 3,
              borderRadius: BorderRadius.circular(16),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(s['lineFocusDimness']),
                    Slider(
                      value: dimness,
                      min: minLineDimness,
                      max: maxLineDimness,
                      divisions: 12,
                      label: '${(dimness * 100).round()}%',
                      semanticFormatterCallback: (v) =>
                          '${s['lineFocusDimness']} ${(v * 100).round()}%',
                      onChanged: (v) => setState(() => _draftDimness = v),
                      onChangeEnd: (v) {
                        _draftDimness = null;
                        widget.onSettings(
                          dimness: v.clamp(minLineDimness, maxLineDimness),
                        );
                      },
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<int>(
                      segments: [
                        ButtonSegment(
                          value: 1,
                          label: Text(s['lineFocusOneLine']),
                        ),
                        ButtonSegment(
                          value: 3,
                          label: Text(s['lineFocusThreeLines']),
                        ),
                      ],
                      selected: {widget.lineCount},
                      onSelectionChanged: (v) =>
                          widget.onSettings(lineCount: v.single),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
    ],
  );
}

/// Darkens everything except the band.
class LineFocusPainter extends CustomPainter {
  LineFocusPainter({required this.band, required this.dimness, super.repaint});
  final ({Rect rect, double slope})? Function() band;
  final double dimness;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size);
    if (band() case (:final rect, :final slope)) {
      final tilt = slope * rect.width / 2;
      path.addPolygon([
        rect.topLeft.translate(0, -tilt),
        rect.topRight.translate(0, tilt),
        rect.bottomRight.translate(0, tilt),
        rect.bottomLeft.translate(0, -tilt),
      ], true);
    }
    canvas.drawPath(
      path,
      Paint()..color = Colors.black.withValues(alpha: dimness),
    );
  }

  @override
  bool shouldRepaint(LineFocusPainter old) => true;
}
