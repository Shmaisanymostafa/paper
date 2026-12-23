// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/translation_text.dart';
import '../services/text_translator.dart';
import 'strings.dart';

/// Shows the translation of [text] over the page.
Future<void> showTranslationSheet(
  BuildContext context, {
  required String text,
  required PaperStrings strings,
  required TextTranslator translator,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  constraints: const BoxConstraints(maxWidth: 640),
  builder: (_) =>
      TranslationSheet(text: text, strings: strings, translator: translator),
);

class TranslationSheet extends StatefulWidget {
  const TranslationSheet({
    required this.text,
    required this.strings,
    required this.translator,
    super.key,
  });

  /// The most characters translated at once.
  static const maxLength = 10000;

  final String text;
  final PaperStrings strings;
  final TextTranslator translator;

  @override
  State<TranslationSheet> createState() => _TranslationSheetState();
}

class _TranslationSheetState extends State<TranslationSheet> {
  late final bool _cut = widget.text.length > TranslationSheet.maxLength;
  late final List<String> _paragraphs = translationParagraphs(
    _cut ? widget.text.substring(0, TranslationSheet.maxLength) : widget.text,
  );
  late TranslationDirection? _direction = translationDirection(widget.text);
  final _translated = <String>[];
  bool _failed = false;
  // Goes up when a newer translation replaces the one still running.
  int _run = 0;

  PaperStrings get s => widget.strings;
  bool get _done => _translated.length == _paragraphs.length;

  @override
  void initState() {
    super.initState();
    unawaited(_translate());
  }

  /// One paragraph at a time, so a long text shows its start early and closing
  /// the sheet stops the rest.
  Future<void> _translate() async {
    final direction = _direction;
    if (direction == null) return;
    final run = ++_run;
    try {
      for (final paragraph in _paragraphs.skip(_translated.length).toList()) {
        final result = await widget.translator.translate([
          paragraph,
        ], direction);
        if (!mounted || run != _run) return;
        setState(() => _translated.add(result.single.trim()));
      }
    } catch (_) {
      if (mounted && run == _run) setState(() => _failed = true);
    }
  }

  void _restart({bool switchDirection = false}) {
    setState(() {
      _failed = false;
      if (switchDirection) {
        _translated.clear();
        _direction = _direction == TranslationDirection.arabicToEnglish
            ? TranslationDirection.englishToArabic
            : TranslationDirection.arabicToEnglish;
      }
    });
    unawaited(_translate());
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _translated.join('\n\n')));
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    Navigator.pop(context);
    messenger.showSnackBar(SnackBar(content: Text(s['copied'])));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final direction = _direction;
    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    if (direction == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
        child: Text(s['translateNoText']),
      );
    }
    TextDirection side(bool arabic) =>
        arabic ? TextDirection.rtl : TextDirection.ltr;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(24, 0, 12, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  s[direction.toArabic
                      ? 'translateToArabic'
                      : 'translateToEnglish'],
                  style: theme.textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: s['translateSwitch'],
                onPressed: () => _restart(switchDirection: true),
                icon: const Icon(Icons.swap_horiz),
              ),
              IconButton(
                tooltip: s['copy'],
                onPressed: _done ? _copy : null,
                icon: const Icon(Icons.copy),
              ),
            ],
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_translated.isNotEmpty)
                  SelectableText(
                    _translated.join('\n\n'),
                    textDirection: side(direction.toArabic),
                    style: theme.textTheme.bodyLarge,
                  ),
                if (_failed) ...[
                  const SizedBox(height: 12),
                  Text(
                    s['translateFailed'],
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: _restart,
                      child: Text(s['translateRetry']),
                    ),
                  ),
                ] else if (!_done)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(s['translateWorking'], style: quiet),
                    ),
                  ),
                const SizedBox(height: 12),
                Text(
                  [s['translateNote'], if (_cut) s['translateCut']].join(' '),
                  style: quiet,
                ),
                ExpansionTile(
                  title: Text(s['translateOriginal']),
                  tilePadding: EdgeInsets.zero,
                  shape: const Border(),
                  childrenPadding: const EdgeInsets.only(bottom: 8),
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SelectableText(
                      _paragraphs.join('\n\n'),
                      textDirection: side(!direction.toArabic),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
