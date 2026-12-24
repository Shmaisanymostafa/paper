// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'package:flutter/scheduler.dart';

/// Tells whether a page is still gliding when a finger lands on it. That touch
/// stops the page and is not a tap.
class PageGlide {
  DateTime? _movedAt;
  Duration? _movedFrame;

  /// Call each time the page scrolls.
  void moved() {
    _movedAt = DateTime.now();
    _movedFrame = SchedulerBinding.instance.currentSystemFrameTimeStamp;
  }

  void clear() => _movedAt = _movedFrame = null;

  bool get isMoving {
    final movedAt = _movedAt;
    if (movedAt == null) return false;
    if (DateTime.now().difference(movedAt) <
        const Duration(milliseconds: 100)) {
      return true;
    }
    // On a slow device the next frame can take longer than that: the page moved
    // in the latest frame, and another one is on its way.
    final scheduler = SchedulerBinding.instance;
    return scheduler.hasScheduledFrame &&
        scheduler.currentSystemFrameTimeStamp == _movedFrame;
  }
}
