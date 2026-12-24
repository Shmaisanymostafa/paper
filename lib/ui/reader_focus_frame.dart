// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Focus controls never cover modal routes. A visible, labeled escape hatch
/// remains available even when the reader's normal chrome is hidden.
class ReaderFocusFrame extends StatelessWidget {
  const ReaderFocusFrame({
    required this.focused,
    required this.onRestore,
    required this.restoreLabel,
    required this.child,
    this.onSearch,
    this.onLeaveLines,
    this.onStepLine,
    super.key,
  });
  final bool focused;
  final VoidCallback onRestore;
  final String restoreLabel;
  final Widget child;
  final VoidCallback? onSearch;

  /// Set while line focus is on: Escape leaves it before anything else.
  final VoidCallback? onLeaveLines;
  final void Function({required bool forward})? onStepLine;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      if (onLeaveLines != null || focused)
        const SingleActivator(LogicalKeyboardKey.escape):
            onLeaveLines ?? onRestore,
      if (onStepLine != null) ...{
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            onStepLine!(forward: true),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            onStepLine!(forward: false),
      },
      if (onSearch != null) ...{
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            onSearch!,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): onSearch!,
      },
    },
    child: Focus(
      autofocus: true,
      child: Stack(
        children: [
          child,
          if (focused)
            PositionedDirectional(
              top: 8,
              end: 8,
              child: SafeArea(
                child: Material(
                  elevation: 2,
                  borderRadius: BorderRadius.circular(24),
                  child: IconButton(
                    tooltip: restoreLabel,
                    onPressed: onRestore,
                    icon: const Icon(Icons.visibility_outlined),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
