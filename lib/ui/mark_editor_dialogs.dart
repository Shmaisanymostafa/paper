// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'package:material_ui/material_ui.dart';

import '../domain/library.dart';
import '../domain/page_marks.dart';
import '../services/pdf_drawing.dart';
import 'strings.dart';

const _textColors = [0x000000, 0x1B2A6B, 0xB3261E, 0x1E7B34, 0xFFFFFF];

bool _canWrite(TextShaper shaper, String text) {
  try {
    shaper.measure(text, 10);
    return true;
  } on LibraryFormatException {
    return false;
  }
}

TextDirection? _direction(String text) => text.trim().isEmpty
    ? null
    : RegExp('[\u0590-\u08FF]').hasMatch(text)
    ? TextDirection.rtl
    : TextDirection.ltr;

/// Asks for text and its look. The returned mark keeps the initial box.
Future<TextMark?> editTextMark(
  BuildContext context, {
  required PaperStrings strings,
  required TextShaper shaper,
  required TextMark initial,
}) => showDialog<TextMark>(
  context: context,
  builder: (_) => _TextDialog(strings, shaper, initial),
);

class _TextDialog extends StatefulWidget {
  const _TextDialog(this.s, this.shaper, this.initial);
  final PaperStrings s;
  final TextShaper shaper;
  final TextMark initial;
  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final _text = TextEditingController(text: widget.initial.text);
  late double _size = widget.initial.size;
  late bool _bold = widget.initial.bold;
  late int _color = widget.initial.color;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    final text = _text.text.trimRight();
    if (text.trim().isEmpty) {
      Navigator.pop(context);
      return;
    }
    if (!_canWrite(widget.shaper, text)) {
      setState(() => _error = widget.s['markTextLetters']);
      return;
    }
    final mark = widget.initial;
    Navigator.pop(
      context,
      TextMark(
        mark.page,
        mark.box,
        text: text,
        size: _size,
        bold: _bold,
        color: _color,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    return AlertDialog(
      title: Text(s['markTextTitle']),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 6),
              TextField(
                key: const ValueKey('mark-text-field'),
                controller: _text,
                autofocus: true,
                minLines: 2,
                maxLines: 6,
                maxLength: TextMark.maxLength,
                textDirection: _direction(_text.text),
                onChanged: (_) => setState(() => _error = null),
                decoration: InputDecoration(
                  labelText: s['markTextLabel'],
                  errorText: _error,
                  counterText: '',
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Text('${s['markTextSize']} ${_size.round()}'),
                  Expanded(
                    child: Slider(
                      value: _size.clamp(6, 72),
                      min: 6,
                      max: 72,
                      divisions: 66,
                      label: '${_size.round()}',
                      onChanged: (v) => setState(() => _size = v),
                    ),
                  ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s['markTextBold']),
                value: _bold,
                onChanged: (v) => setState(() => _bold = v),
              ),
              Semantics(
                label: s['markTextColor'],
                container: true,
                child: Wrap(
                  children: [
                    for (final color in _textColors)
                      Semantics(
                        button: true,
                        selected: color == _color,
                        child: InkResponse(
                          radius: 24,
                          onTap: () => setState(() => _color = color),
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: Container(
                              width: 32,
                              height: 32,
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  width: 2,
                                  color: color == _color
                                      ? Theme.of(context).colorScheme.primary
                                      : Colors.transparent,
                                ),
                              ),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Color(0xFF000000 | color),
                                  border: Border.all(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .outlineVariant,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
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
        FilledButton(
          key: const ValueKey('mark-text-done'),
          onPressed: _done,
          child: Text(s['markApply']),
        ),
      ],
    );
  }
}

/// Asks for the new text of an existing line; empty text removes it.
Future<String?> editLine(
  BuildContext context, {
  required PaperStrings strings,
  required TextShaper shaper,
  required String initial,
}) => _askText(
  context,
  strings: strings,
  shaper: shaper,
  title: strings['markChangeTitle'],
  label: strings['markChangeLabel'],
  detail: strings['markChangeDetail'],
  initial: initial,
  maxLength: 500,
);

/// Asks for the text of a form field.
Future<String?> editFieldText(
  BuildContext context, {
  required PaperStrings strings,
  required TextShaper shaper,
  required FormFieldInfo field,
  required String initial,
}) => _askText(
  context,
  strings: strings,
  shaper: shaper,
  title: field.label,
  label: strings['markTextLabel'],
  detail: field.required ? strings['markFieldRequired'] : null,
  initial: initial,
  multiline: field.multiline,
  maxLength: field.maxLength ?? TextMark.maxLength,
  showCount: field.maxLength != null,
);

Future<String?> _askText(
  BuildContext context, {
  required PaperStrings strings,
  required TextShaper shaper,
  required String title,
  required String label,
  required String initial,
  String? detail,
  bool multiline = false,
  int maxLength = TextMark.maxLength,
  bool showCount = false,
}) {
  String? error;
  return showDialog<String>(
    context: context,
    builder: (context) => TextControllerOwner(
      initial: initial,
      builder: (context, controller, setState) {
        void done() {
          final text = controller.text.trim();
          if (!_canWrite(shaper, text)) {
            setState(() => error = strings['markTextLetters']);
            return;
          }
          Navigator.pop(context, text);
        }

        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (detail != null) ...[
                    Text(detail, style: Theme.of(context).textTheme.bodySmall),
                    const SizedBox(height: 12),
                  ] else
                    const SizedBox(height: 6),
                  TextField(
                    key: const ValueKey('ask-text'),
                    controller: controller,
                    autofocus: true,
                    minLines: multiline ? 3 : 1,
                    maxLines: multiline ? 8 : 1,
                    maxLength: maxLength,
                    textDirection: _direction(controller.text),
                    onChanged: (_) => setState(() => error = null),
                    onSubmitted: multiline ? null : (_) => done(),
                    decoration: InputDecoration(
                      labelText: label,
                      errorText: error,
                      counterText: showCount ? null : '',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(strings['cancel']),
            ),
            FilledButton(
              key: const ValueKey('ask-text-done'),
              onPressed: done,
              child: Text(strings['markApply']),
            ),
          ],
        );
      },
    ),
  );
}

/// Asks which choices of a drop-down or list field to use.
Future<List<String>?> chooseFieldOptions(
  BuildContext context, {
  required PaperStrings strings,
  required FormFieldInfo field,
  required List<String> selected,
}) {
  final chosen = {...selected};
  return showDialog<List<String>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(field.label),
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        content: SizedBox(
          width: 380,
          child: ListView(
            shrinkWrap: true,
            children: [
              if (!field.multiple && !field.required)
                ListTile(
                  title: Text(strings['markFieldNone']),
                  onTap: () => Navigator.pop(context, const <String>[]),
                ),
              for (final (value, text) in field.options)
                field.multiple
                    ? CheckboxListTile(
                        title: Text(text),
                        value: chosen.contains(value),
                        onChanged: (on) => setState(
                          () => on == true
                              ? chosen.add(value)
                              : chosen.remove(value),
                        ),
                      )
                    : ListTile(
                        title: Text(text),
                        selected: chosen.contains(value),
                        trailing: chosen.contains(value)
                            ? const Icon(Icons.check)
                            : null,
                        onTap: () => Navigator.pop(context, [value]),
                      ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(strings['cancel']),
          ),
          if (field.multiple)
            FilledButton(
              onPressed: () => Navigator.pop(context, [
                for (final (value, _) in field.options)
                  if (chosen.contains(value)) value,
              ]),
              child: Text(strings['markApply']),
            ),
        ],
      ),
    ),
  );
}

/// Asks for the name of the new document. Null when cancelled.
Future<String?> askNewTitle(
  BuildContext context, {
  required PaperStrings strings,
  required String title,
  required List<String> notes,
}) => showDialog<String>(
  context: context,
  builder: (context) => TextControllerOwner(
    initial: title,
    builder: (context, field, _) => AlertDialog(
      title: Text(strings['editSave']),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final note in notes)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(note),
                ),
              const SizedBox(height: 4),
              TextField(
                key: const ValueKey('new-title'),
                controller: field,
                autofocus: true,
                maxLength: 240,
                decoration: InputDecoration(
                  labelText: strings['editFileName'],
                  counterText: '',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings['cancel']),
        ),
        FilledButton(
          key: const ValueKey('new-title-save'),
          onPressed: () {
            final name = field.text.trim();
            if (name.isNotEmpty) Navigator.pop(context, name);
          },
          child: Text(strings['save']),
        ),
      ],
    ),
  ),
);

/// Keeps a text controller for exactly as long as the dialog using it.
class TextControllerOwner extends StatefulWidget {
  const TextControllerOwner({
    required this.initial,
    required this.builder,
    super.key,
  });
  final String initial;
  final Widget Function(
    BuildContext context,
    TextEditingController controller,
    StateSetter setState,
  )
  builder;

  @override
  State<TextControllerOwner> createState() => _TextControllerOwnerState();
}

class _TextControllerOwnerState extends State<TextControllerOwner> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _controller, setState);
}
