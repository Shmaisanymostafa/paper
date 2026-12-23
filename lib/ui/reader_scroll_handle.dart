// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// How far down the scrollable range [top] is, from 0 to 1.
double scrollFraction({
  required double top,
  required double start,
  required double end,
}) => end <= start ? 0 : ((top - start) / (end - start)).clamp(0.0, 1.0);

/// Appears at the side of a long PDF while it scrolls, shows the page number,
/// and can be dragged through the whole document.
class ReaderScrollHandle extends StatefulWidget {
  const ReaderScrollHandle({
    required this.controller,
    required this.page,
    required this.pageCount,
    this.topInset = 0,
    this.bottomInset = 0,
    this.onDragStart,
    super.key,
  });

  /// Must already be attached to a ready viewer of the same size as this.
  final PdfViewerController controller;
  final int page, pageCount;

  /// Space the reading controls take, whether they are showing or not.
  final double topInset, bottomInset;
  final VoidCallback? onDragStart;

  static const height = 48.0;

  /// Shorter documents are quicker to swipe through.
  static const minimumScreens = 4;

  @override
  State<ReaderScrollHandle> createState() => _ReaderScrollHandleState();
}

class _ReaderScrollHandleState extends State<ReaderScrollHandle> {
  Timer? _hideTimer;
  bool _visible = false, _dragging = false;
  double _dragTop = 0, _lastY = 0, _lastZoom = 0;

  PdfViewerController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _lastY = _controller.value.yZoomed;
    _lastZoom = _controller.value.zoom;
    _controller.addListener(_moved);
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _controller.removeListener(_moved);
    super.dispose();
  }

  void _moved() {
    // The viewer can move the page while it is being laid out.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _moved());
      return;
    }
    if (!mounted || !_controller.isReady) return;
    final y = _controller.value.yZoomed, zoom = _controller.value.zoom;
    final scrolled =
        (y - _lastY).abs() > 0.5 && (zoom - _lastZoom).abs() < 1e-6;
    _lastY = y;
    _lastZoom = zoom;
    if (scrolled) {
      _visible = true;
      _hideLater();
    }
    if (_visible) setState(() {});
  }

  void _hideLater() {
    _hideTimer?.cancel();
    if (_dragging) return;
    _hideTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _visible = false);
    });
  }

  ({double start, double end}) get _range {
    final margin = _controller.params.boundaryMargin ?? EdgeInsets.zero;
    return (
      start: -margin.top,
      end:
          _controller.documentSize.height +
          margin.bottom -
          _controller.visibleRect.height,
    );
  }

  void _startDrag(double top) {
    _hideTimer?.cancel();
    _dragging = true;
    _dragTop = top;
    _controller.beginUserScroll();
    widget.onDragStart?.call();
  }

  void _drag(double delta, double trackTop, double trackLength) {
    if (!_dragging || trackLength <= 0) return;
    _dragTop += delta;
    final fraction = ((_dragTop - trackTop) / trackLength).clamp(0.0, 1.0);
    final range = _range;
    _controller.value = _controller.value.clone()
      ..y = -(range.start + (range.end - range.start) * fraction);
  }

  void _endDrag() {
    if (!_dragging) return;
    _dragging = false;
    _controller.endUserScroll();
    _hideLater();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (!_controller.isReady) return const SizedBox.shrink();
      final range = _range;
      final screen = _controller.visibleRect.height;
      final trackTop = widget.topInset + 8;
      final trackLength =
          constraints.maxHeight -
          widget.bottomInset -
          8 -
          ReaderScrollHandle.height -
          trackTop;
      if (trackLength <= 0 ||
          range.end - range.start <
              screen * (ReaderScrollHandle.minimumScreens - 1)) {
        return const SizedBox.shrink();
      }
      final top =
          trackTop +
          trackLength *
              scrollFraction(
                top: _controller.visibleRect.top,
                start: range.start,
                end: range.end,
              );
      final colors = Theme.of(context).colorScheme;
      return Stack(
        children: [
          PositionedDirectional(
            top: top,
            end: 0,
            height: ReaderScrollHandle.height,
            child: IgnorePointer(
              ignoring: !_visible,
              child: AnimatedOpacity(
                opacity: _visible ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                // Screen readers have the page buttons and "Go to page".
                child: ExcludeSemantics(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragStart: (_) => _startDrag(top),
                    onVerticalDragUpdate: (details) =>
                        _drag(details.delta.dy, trackTop, trackLength),
                    onVerticalDragEnd: (_) => _endDrag(),
                    onVerticalDragCancel: _endDrag,
                    child: Material(
                      elevation: 3,
                      color: colors.secondaryContainer,
                      borderRadius: const BorderRadiusDirectional.horizontal(
                        start: Radius.circular(24),
                      ),
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(
                          start: 14,
                          end: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${widget.page} / ${widget.pageCount}',
                              textDirection: TextDirection.ltr,
                              style: Theme.of(context).textTheme.labelLarge
                                  ?.copyWith(
                                    color: colors.onSecondaryContainer,
                                  ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              Icons.unfold_more,
                              size: 20,
                              color: colors.onSecondaryContainer,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}
