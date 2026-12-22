// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart' hide PdfRect;

import '../data/library_repository.dart';
import '../data/signature_store.dart';
import '../domain/library.dart';
import '../domain/page_edit.dart';
import '../domain/page_marks.dart';
import '../services/document_tools.dart';
import '../services/page_scan.dart';
import '../services/pdf_drawing.dart';
import '../services/picture_picker.dart';
import 'mark_editor_dialogs.dart';
import 'signatures.dart';
import 'strings.dart';

enum _Mode { move, changeText, blackout }

/// One thing on a page, with a key that stays the same while it moves.
typedef _Item = ({int key, PageMark mark});

typedef _Step = ({List<_Item> items, Map<String, FormValue> fields});

/// A line of text already on the page.
typedef PageTextLine = ({PageBox box, String text});

final _arabic = RegExp('[\u0590-\u08FF\uFB1D-\uFEFC]');

/// Sign, write on, fill in, change and black out pages. Nothing is written
/// until the person saves; the result is a new library document.
class MarkEditorScreen extends StatefulWidget {
  const MarkEditorScreen({
    required this.repository,
    required this.document,
    required this.strings,
    this.initialPage = 1,
    this.tools,
    this.pictures = const PicturePicker(),
    super.key,
  });
  final LibraryRepository repository;
  final PaperDocument document;
  final PaperStrings strings;
  final int initialPage;
  final DocumentTools? tools;
  final PicturePicker pictures;

  @override
  State<MarkEditorScreen> createState() => _MarkEditorScreenState();
}

class _MarkEditorScreenState extends State<MarkEditorScreen> {
  late final _tools = widget.tools ?? DocumentTools(widget.repository);
  late final _signatures = SignatureStore(widget.repository.root);
  final _zoom = TransformationController();
  Uint8List? _bytes;
  PdfDocument? _pdf;
  TextShaper? _shaper;
  List<FormFieldInfo> _form = const [];
  List<_Item> _items = const [];
  Map<String, FormValue> _fields = const {};
  final _undo = <_Step>[];
  final _lines = <int, Future<List<PageTextLine>>>{};
  int _page = 1, _nextKey = 0;
  int? _selected;
  _Mode _mode = _Mode.move;
  Offset? _dragStart;
  Rect? _draft;
  bool _busy = false;
  String? _error;
  PaperStrings get s => widget.strings;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _zoom.dispose();
    unawaited(_pdf?.dispose());
    super.dispose();
  }

  Future<void> _start() async {
    PdfDocument? pdf;
    try {
      final bytes = await _tools.read(widget.document);
      await pdfrxFlutterInitialize();
      try {
        pdf = await PdfDocument.openData(
          bytes,
          passwordProvider: () async => null,
        );
      } on PdfPasswordException {
        if (mounted) setState(() => _error = s['toolProtected']);
        return;
      }
      if (pdf.isEncrypted || pdf.pages.isEmpty) {
        await pdf.dispose();
        if (mounted) setState(() => _error = s['toolProtected']);
        return;
      }
      final shaper = await _tools.textShaper();
      List<FormFieldInfo> form;
      try {
        form = await _tools.formFields(bytes);
      } on LibraryFormatException {
        await pdf.dispose();
        if (mounted) setState(() => _error = s['toolError']);
        return;
      }
      if (!mounted) {
        await pdf.dispose();
        return;
      }
      setState(() {
        _bytes = bytes;
        _pdf = pdf;
        _shaper = shaper;
        _form = form;
        _page = widget.initialPage.clamp(1, pdf!.pages.length);
      });
    } catch (_) {
      await pdf?.dispose();
      if (mounted) setState(() => _error = s['toolError']);
    }
  }

  PdfPage get _current => _pdf!.pages[_page - 1];
  bool get _changed => _items.isNotEmpty || _fields.isNotEmpty;

  _Item? get _selectedItem {
    for (final item in _items) {
      if (item.key == _selected && item.mark.page == _page) return item;
    }
    return null;
  }

  void _remember() {
    _undo.add((items: _items, fields: _fields));
    if (_undo.length > 100) _undo.removeAt(0);
  }

  void _undoLast() {
    if (_undo.isEmpty) return;
    setState(() {
      final step = _undo.removeLast();
      _items = step.items;
      _fields = step.fields;
      _selected = null;
    });
  }

  void _add(PageMark mark, {bool select = true}) => setState(() {
    _remember();
    final key = _nextKey++;
    _items = [..._items, (key: key, mark: mark)];
    _selected = select ? key : null;
    if (select) _mode = _Mode.move;
  });

  void _replace(int key, PageMark mark, {bool remember = true}) => setState(() {
    if (remember) _remember();
    _items = [
      for (final item in _items)
        if (item.key == key) (key: key, mark: mark) else item,
    ];
  });

  void _remove(int key) => setState(() {
    _remember();
    _items = _items.where((i) => i.key != key).toList();
    _selected = null;
  });

  void _show(String key) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(s[key])));
  }

  void _setMode(_Mode mode) => setState(() {
    _mode = _mode == mode ? _Mode.move : mode;
    _selected = null;
    _draft = null;
  });

  void _goTo(int page) {
    final count = _pdf?.pages.length ?? 0;
    if (page < 1 || page > count || page == _page) return;
    setState(() {
      _page = page;
      _selected = null;
      _draft = null;
      _zoom.value = Matrix4.identity();
    });
  }

  /// A box of the wanted shape in the middle of the page, or below what was
  /// already added there, so new things do not hide earlier ones.
  PageBox _place(double width, double height) {
    final page = _current;
    final w = math.min(width, page.width * 0.9);
    final h = height * w / width;
    final scale = h > page.height * 0.6 ? page.height * 0.6 / h : 1.0;
    var box = PageBox(
      (page.width - w * scale) / 2,
      page.height * 0.45 - h * scale / 2,
      w * scale,
      h * scale,
    );
    final others = [
      for (final item in _items)
        if (item.mark.page == _page && item.mark is! BlackoutMark)
          item.mark.box,
    ]..sort((a, b) => a.top.compareTo(b.top));
    for (final other in others) {
      if (box.left < other.right &&
          other.left < box.right &&
          box.top < other.bottom &&
          other.top < box.bottom) {
        box = box.moved(0, other.bottom + 8 - box.top);
      }
    }
    // No room left: put it in the middle, on top.
    return box.bottom <= page.height
        ? box
        : box.moved(0, page.height * 0.45 - h * scale / 2 - box.top);
  }

  /// Keeps at least a corner of [box] on the page.
  PageBox _inside(PageBox box) {
    const grip = 12.0;
    final page = _current;
    return PageBox(
      box.left.clamp(grip - box.width, page.width - grip),
      box.top.clamp(grip - box.height, page.height - grip),
      box.width,
      box.height,
    );
  }

  Future<void> _addSignature() async {
    final signature = await chooseSignature(
      context,
      store: _signatures,
      strings: s,
      pictures: widget.pictures,
    );
    if (signature == null || !mounted) return;
    final width = math.min(180.0, 90 * signature.aspectRatio);
    _add(
      SignatureMark(
        _page,
        _place(width, width / signature.aspectRatio),
        signature,
      ),
    );
  }

  Future<void> _addPicture() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final chosen = widget.pictures.hasGallery
          ? await widget.pictures.choosePhotos(multiple: false)
          : await widget.pictures.chooseFiles(multiple: false);
      if (chosen.isEmpty) return;
      final bytes = chosen.first;
      if (bytes == null) {
        _show('markPictureError');
        return;
      }
      final (picture, ratio) = await _prepare(bytes);
      if (!mounted) return;
      final width = math.min(240.0, 200 * ratio);
      _add(ImageMark(_page, _place(width, width / ratio), picture));
    } catch (_) {
      _show('markPictureError');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static Future<(Uint8List, double)> _prepare(Uint8List bytes) =>
      Isolate.run(() => pictureForPage(bytes));

  /// [mark] with a box that fits its text.
  TextMark _fitted(TextMark mark) {
    final width = _shaper!.measure(mark.text, mark.size, bold: mark.bold);
    final lines = '\n'.allMatches(mark.text).length + 1;
    final box = PageBox(
      mark.box.left,
      mark.box.top,
      math.max(8, width),
      mark.size * TextMark.lineHeight * lines,
    );
    return mark.at(box);
  }

  Future<void> _addText() async {
    final mark = await editTextMark(
      context,
      strings: s,
      shaper: _shaper!,
      initial: TextMark(
        _page,
        PageBox(_current.width * 0.2, _current.height * 0.4, 10, 10),
        text: '',
      ),
    );
    if (mark == null || !mounted) return;
    final fitted = _fitted(mark);
    _add(fitted.at(_place(fitted.box.width, fitted.box.height)));
    // A long line keeps its size even when it is wider than the page.
    final added = _items.last;
    _replace(added.key, _fitted(added.mark as TextMark), remember: false);
  }

  Future<void> _editSelected(_Item item) async {
    final mark = item.mark;
    if (mark is! TextMark) return;
    final next = await editTextMark(
      context,
      strings: s,
      shaper: _shaper!,
      initial: mark,
    );
    if (next != null && mounted) _replace(item.key, _fitted(next));
  }

  void _resize(_Item item, double factor, {bool remember = true}) {
    final mark = item.mark, box = mark.box;
    if (mark is TextMark) {
      final size = (mark.size * factor).clamp(5.0, 200.0);
      _replace(
        item.key,
        _fitted(
          TextMark(
            mark.page,
            box,
            text: mark.text,
            size: size,
            color: mark.color,
            bold: mark.bold,
          ),
        ),
        remember: remember,
      );
      return;
    }
    final width = (box.width * factor).clamp(10.0, _current.width * 2);
    final height = box.height * width / box.width;
    _replace(
      item.key,
      mark.at(PageBox(box.left, box.top, width, height)),
      remember: remember,
    );
  }

  /// Puts the same mark at the same place on every other page.
  void _copyToAll(_Item item) => setState(() {
    _remember();
    final mark = item.mark, box = mark.box;
    _items = [
      ..._items,
      for (var page = 1; page <= _pdf!.pages.length; page++)
        if (page != mark.page)
          (
            key: _nextKey++,
            mark: switch (mark) {
              SignatureMark() => SignatureMark(page, box, mark.signature),
              ImageMark() => ImageMark(page, box, mark.bytes),
              TextMark() => TextMark(
                page,
                box,
                text: mark.text,
                size: mark.size,
                color: mark.color,
                bold: mark.bold,
              ),
              BlackoutMark() => BlackoutMark(page, box),
              TextReplacement() => mark,
            },
          ),
    ];
  });

  Future<List<PageTextLine>> _pageLines(int page) =>
      _lines.putIfAbsent(page, () async {
        final source = _pdf!.pages[page - 1];
        final text = await source.loadStructuredText();
        return groupLines([
          for (final f in text.fragments)
            if (f.text.trim().isNotEmpty)
              (box: DocumentTools.shownBox(f.bounds, source), text: f.text),
        ]);
      });

  Future<void> _changeLine(PageTextLine line) async {
    if (_busy) return;
    final page = _page;
    final previous = _items
        .where((i) => i.mark is TextReplacement && i.mark.page == page)
        .where((i) => _sameBox(i.mark.box, line.box))
        .firstOrNull;
    final original = line.text.trim();
    final text = await editLine(
      context,
      strings: s,
      shaper: _shaper!,
      initial: previous == null
          ? original
          : (previous.mark as TextReplacement).text,
    );
    if (text == null || !mounted) return;
    if (text == original) {
      if (previous != null) _remove(previous.key);
      return;
    }
    final change = TextReplacement(
      page,
      line.box,
      original: original,
      text: text,
    );
    setState(() => _busy = true);
    try {
      if (!await _tools.canReplaceText(_bytes!, change)) {
        _show('markChangeError');
        return;
      }
      if (!mounted) return;
      previous == null
          ? _add(change, select: false)
          : _replace(previous.key, change);
    } catch (_) {
      _show('markChangeError');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static bool _sameBox(PageBox a, PageBox b) =>
      (a.left - b.left).abs() < 0.5 && (a.top - b.top).abs() < 0.5;

  FormValue _valueOf(FormFieldInfo field) =>
      _fields[field.name] ??
      switch (field.kind) {
        FormFieldKind.text => FormValue.text(field.value),
        FormFieldKind.checkBox => FormValue.check(field.checked),
        _ => FormValue.choice(field.selected),
      };

  void _setField(FormFieldInfo field, FormValue value) => setState(() {
    _remember();
    _fields = {..._fields, field.name: value};
  });

  Future<void> _fill(FormFieldInfo field, FormFieldPlace place) async {
    setState(() => _selected = null);
    final value = _valueOf(field);
    switch (field.kind) {
      case FormFieldKind.checkBox:
        _setField(field, FormValue.check(!(value.checked ?? false)));
      case FormFieldKind.radio:
        if (place.option case final option?) {
          _setField(field, FormValue.choice([option]));
        }
      case FormFieldKind.text:
        final text = await editFieldText(
          context,
          strings: s,
          shaper: _shaper!,
          field: field,
          initial: value.text ?? '',
        );
        if (text != null && mounted) _setField(field, FormValue.text(text));
      case FormFieldKind.dropDown || FormFieldKind.list:
        final choices = await chooseFieldOptions(
          context,
          strings: s,
          field: field,
          selected: value.choices ?? const [],
        );
        if (choices != null && mounted) {
          _setField(field, FormValue.choice(choices));
        }
    }
  }

  Future<void> _save() async {
    if (!_changed || _busy) return;
    setState(() => _busy = true);
    try {
      final blackout = _items.any((i) => i.mark is BlackoutMark);
      final signed = await _tools.hasDigitalSignature(_bytes!);
      if (!mounted) return;
      final title = await askNewTitle(
        context,
        strings: s,
        title: editedTitle(widget.document.title, s['editedSuffix']),
        notes: [
          s['markSaveDetail'],
          if (blackout) s['markSaveBlackout'],
          if (signed) s['markSaveSigned'],
        ],
      );
      if (title == null || !mounted) return;
      final bytes = await _tools.applyChanges(
        _bytes!,
        PageChanges(marks: [for (final i in _items) i.mark], fields: _fields),
      );
      final saved = await _tools.saveToLibrary(
        bytes,
        title: title,
        pageCount: _pdf!.pages.length,
      );
      if (mounted) Navigator.pop(context, saved);
    } catch (_) {
      _show('markSaveError');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmDiscard() async {
    if (_busy) return false;
    if (!_changed) return true;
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

  void _nudge(double dx, double dy) {
    final item = _selectedItem;
    if (item == null || _busy) return;
    _replace(item.key, item.mark.at(_inside(item.mark.box.moved(dx, dy))));
  }

  @override
  Widget build(BuildContext context) {
    final ready = _pdf != null && _error == null;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmDiscard() && context.mounted) Navigator.pop(context);
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              _nudge(-2, 0),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
              _nudge(2, 0),
          const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
              _nudge(0, -2),
          const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
              _nudge(0, 2),
          const SingleActivator(LogicalKeyboardKey.delete): () {
            final item = _selectedItem;
            if (item != null && !_busy) _remove(item.key);
          },
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            appBar: AppBar(
              title: Text(s['markTitle']),
              actions: [
                IconButton(
                  tooltip: s['editUndo'],
                  onPressed: _undo.isEmpty || _busy ? null : _undoLast,
                  icon: const Icon(Icons.undo),
                ),
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 12),
                  child: FilledButton(
                    key: const ValueKey('mark-save'),
                    onPressed: ready && _changed && !_busy ? _save : null,
                    child: Text(s['save']),
                  ),
                ),
              ],
            ),
            body: _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_error!, textAlign: TextAlign.center),
                    ),
                  )
                : !ready
                ? const Center(child: CircularProgressIndicator())
                : SafeArea(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          height: 4,
                          child: _busy ? const LinearProgressIndicator() : null,
                        ),
                        _hint(),
                        Expanded(child: _canvas()),
                        if (_selectedItem case final item?) _selectedBar(item),
                        _pageBar(),
                        _toolbar(),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _hint() {
    final style = Theme.of(context).textTheme.bodySmall;
    Widget text(String key) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Text(s[key], style: style, textAlign: TextAlign.center),
    );
    return switch (_mode) {
      _Mode.blackout => text('markHintBlackout'),
      _Mode.changeText => FutureBuilder(
        future: _pageLines(_page),
        builder: (_, lines) => text(
          lines.data?.isEmpty ?? false ? 'markHintNoText' : 'markHintChange',
        ),
      ),
      _Mode.move => text(
        _form.any((f) => f.places.any((p) => p.page == _page))
            ? 'markHintForm'
            : 'markHintMove',
      ),
    };
  }

  Widget _canvas() => LayoutBuilder(
    builder: (context, constraints) {
      final page = _current;
      final scale = math.min(
        (constraints.maxWidth - 24) / page.width,
        (constraints.maxHeight - 16) / page.height,
      );
      if (scale <= 0) return const SizedBox.shrink();
      final size = Size(page.width * scale, page.height * scale);
      return ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: InteractiveViewer(
          transformationController: _zoom,
          minScale: 1,
          maxScale: 6,
          panEnabled: _mode != _Mode.blackout,
          child: Center(
            child: SizedBox.fromSize(
              size: size,
              // Page positions are physical, whatever the app's language.
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: _pageStack(size, scale),
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _pageStack(Size size, double scale) {
    final here = _items.where((i) => i.mark.page == _page).toList();
    final selected = _selectedItem;
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        Positioned.fill(
          child: PdfPageView(
            key: ValueKey(_page),
            document: _pdf,
            pageNumber: _page,
            maximumDpi: 200,
            backgroundColor: Colors.white,
            decoration: const BoxDecoration(color: Colors.white),
          ),
        ),
        Positioned.fill(
          child: GestureDetector(
            key: const ValueKey('mark-page'),
            behavior: HitTestBehavior.opaque,
            // An area starts where the finger went down.
            dragStartBehavior: DragStartBehavior.down,
            onTap: () => setState(() => _selected = null),
            onPanStart: _mode == _Mode.blackout ? _startArea : null,
            onPanUpdate: _mode == _Mode.blackout
                ? (d) => _growArea(d, size)
                : null,
            onPanEnd: _mode == _Mode.blackout ? (_) => _endArea(scale) : null,
          ),
        ),
        if (_mode == _Mode.move)
          for (final field in _form)
            for (final (i, place) in field.places.indexed)
              if (place.page == _page) _fieldBox(field, i, place, scale),
        for (final item in here)
          if (item.mark is TextReplacement) _itemBox(item, scale),
        if (_mode == _Mode.changeText)
          Positioned.fill(
            child: FutureBuilder(
              future: _pageLines(_page),
              builder: (context, lines) => Stack(
                children: [
                  for (final line in lines.data ?? const <PageTextLine>[])
                    _lineBox(line, scale),
                ],
              ),
            ),
          ),
        if (_mode != _Mode.changeText)
          for (final item in here)
            if (item.mark is! TextReplacement) _itemBox(item, scale),
        if (_draft != null)
          Positioned.fromRect(
            rect: _draft!,
            child: const ColoredBox(color: Color(0xB3000000)),
          ),
        if (selected != null && _mode == _Mode.move) _handle(selected, scale),
      ],
    );
  }

  void _startArea(DragStartDetails d) => setState(() {
    _dragStart = d.localPosition;
    _draft = null;
  });

  void _growArea(DragUpdateDetails d, Size size) {
    final start = _dragStart;
    if (start == null) return;
    setState(
      () => _draft = Rect.fromPoints(
        start,
        d.localPosition,
      ).intersect(Offset.zero & size),
    );
  }

  void _endArea(double scale) {
    final draft = _draft;
    _dragStart = null;
    if (draft == null || draft.width < 4 || draft.height < 4) {
      setState(() => _draft = null);
      return;
    }
    _draft = null;
    _add(
      BlackoutMark(
        _page,
        PageBox(
          draft.left / scale,
          draft.top / scale,
          draft.width / scale,
          draft.height / scale,
        ),
      ),
      select: false,
    );
  }

  Positioned _at(PageBox box, double scale, Widget child) => Positioned(
    left: box.left * scale,
    top: box.top * scale,
    width: box.width * scale,
    height: box.height * scale,
    child: child,
  );

  Widget _lineBox(PageTextLine line, double scale) => _at(
    PageBox(
      line.box.left - 1.5,
      line.box.top - 1.5,
      line.box.width + 3,
      line.box.height + 3,
    ),
    scale,
    Semantics(
      button: true,
      label: line.text,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => unawaited(_changeLine(line)),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xFF047283)),
            color: const Color(0x14047283),
          ),
        ),
      ),
    ),
  );

  Widget _itemBox(_Item item, double scale) {
    final mark = item.mark;
    final selected = item.key == _selected;
    final content = switch (mark) {
      SignatureMark() => FittedBox(
        fit: BoxFit.fill,
        child: SizedBox(
          width: 100 * mark.signature.aspectRatio,
          height: 100,
          child: SignatureView(mark.signature),
        ),
      ),
      ImageMark() => Image.memory(
        mark.bytes,
        fit: BoxFit.fill,
        gaplessPlayback: true,
      ),
      BlackoutMark() => const ColoredBox(color: Colors.black),
      TextMark() => _textPreview(mark, scale),
      TextReplacement() => ColoredBox(
        color: const Color(0xFFFFF8E1),
        child: mark.text.isEmpty
            ? null
            : FittedBox(
                fit: BoxFit.contain,
                alignment: _arabic.hasMatch(mark.text)
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                child: Text(
                  mark.text,
                  textDirection: _arabic.hasMatch(mark.text)
                      ? TextDirection.rtl
                      : TextDirection.ltr,
                  style: _pageStyle(mark.text, 14, 0, false),
                ),
              ),
      ),
    };
    final label = switch (mark) {
      SignatureMark() => s['markSignature'],
      ImageMark() => s['markPicture'],
      BlackoutMark() => s['markBlackout'],
      TextMark() => mark.text,
      TextReplacement() => mark.text,
    };
    if (mark is TextReplacement) {
      return _at(
        mark.box,
        scale,
        IgnorePointer(
          child: Semantics(label: label, child: content),
        ),
      );
    }
    void select() => setState(() {
      _mode = _Mode.move;
      _selected = item.key;
    });
    return _at(
      mark.box,
      scale,
      Semantics(
        label: label,
        selected: selected,
        button: true,
        child: GestureDetector(
          key: ValueKey('mark-${item.key}'),
          behavior: HitTestBehavior.opaque,
          onTap: select,
          onDoubleTap: mark is TextMark
              ? () => unawaited(_editSelected(item))
              : null,
          onPanStart: (_) {
            _remember();
            select();
          },
          onPanUpdate: (d) {
            final now = _items.where((i) => i.key == item.key).firstOrNull;
            if (now == null) return;
            _replace(
              item.key,
              now.mark.at(
                _inside(
                  now.mark.box.moved(d.delta.dx / scale, d.delta.dy / scale),
                ),
              ),
              remember: false,
            );
          },
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: selected
                  ? Border.all(color: const Color(0xFF047283), width: 1.5)
                  : null,
            ),
            child: ExcludeSemantics(child: content),
          ),
        ),
      ),
    );
  }

  Widget _textPreview(TextMark mark, double scale) => OverflowBox(
    alignment: Alignment.topLeft,
    maxWidth: double.infinity,
    maxHeight: double.infinity,
    child: SizedBox(
      width: math.max(mark.box.width * scale, 1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final line in mark.text.split('\n'))
            Text(
              line.isEmpty ? ' ' : line,
              softWrap: false,
              overflow: TextOverflow.visible,
              textScaler: TextScaler.noScaling,
              textDirection: _arabic.hasMatch(line)
                  ? TextDirection.rtl
                  : TextDirection.ltr,
              style: _pageStyle(line, mark.size * scale, mark.color, mark.bold),
            ),
        ],
      ),
    ),
  );

  static TextStyle _pageStyle(String text, double size, int color, bool bold) {
    final arabic = _arabic.hasMatch(text);
    return TextStyle(
      fontFamily: arabic ? 'IBMPlexSansArabic' : 'IBMPlexSans',
      fontWeight: bold
          ? (arabic ? FontWeight.w700 : FontWeight.w600)
          : FontWeight.w400,
      fontSize: size,
      height: TextMark.lineHeight,
      leadingDistribution: TextLeadingDistribution.even,
      letterSpacing: 0,
      color: Color(0xFF000000 | color),
    );
  }

  Widget _handle(_Item item, double scale) {
    const side = 40.0;
    final box = item.mark.box;
    return Positioned(
      left: box.right * scale - side / 2,
      top: box.bottom * scale - side / 2,
      width: side,
      height: side,
      child: GestureDetector(
        key: const ValueKey('mark-resize'),
        behavior: HitTestBehavior.opaque,
        onPanStart: (_) => _remember(),
        onPanUpdate: (d) {
          final now = _selectedItem;
          if (now == null) return;
          final b = now.mark.box;
          if (now.mark is BlackoutMark) {
            _replace(
              now.key,
              BlackoutMark(
                now.mark.page,
                PageBox(
                  b.left,
                  b.top,
                  math.max(6, b.width + d.delta.dx / scale),
                  math.max(6, b.height + d.delta.dy / scale),
                ),
              ),
              remember: false,
            );
            return;
          }
          // Follow the finger along the diagonal, keeping the shape.
          final diagonal = b.width * b.width + b.height * b.height;
          final along =
              (d.delta.dx * b.width + d.delta.dy * b.height) / scale / diagonal;
          _resize(now, math.max(0.2, 1 + along), remember: false);
        },
        child: Center(
          child: Container(
            width: 18,
            height: 18,
            decoration: BoxDecoration(
              color: const Color(0xFF047283),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
            ),
          ),
        ),
      ),
    );
  }

  Widget _fieldBox(
    FormFieldInfo field,
    int index,
    FormFieldPlace place,
    double scale,
  ) {
    final changed = _fields.containsKey(field.name);
    final value = _valueOf(field);
    final on = switch (field.kind) {
      FormFieldKind.checkBox => value.checked ?? false,
      FormFieldKind.radio => value.choices?.contains(place.option) ?? false,
      _ => false,
    };
    final toggle =
        field.kind == FormFieldKind.checkBox ||
        field.kind == FormFieldKind.radio;
    final shown = switch (field.kind) {
      FormFieldKind.text => value.text ?? '',
      FormFieldKind.dropDown || FormFieldKind.list => [
        for (final choice in value.choices ?? const <String>[])
          field.options
              .firstWhere(
                (o) => o.$1 == choice || o.$2 == choice,
                orElse: () => (choice, choice),
              )
              .$2,
      ].join(field.kind == FormFieldKind.list ? '\n' : ', '),
      _ => '',
    };
    final rtl = _arabic.hasMatch(shown);
    return _at(
      place.box,
      scale,
      Semantics(
        button: !toggle,
        checked: toggle ? on : null,
        inMutuallyExclusiveGroup: field.kind == FormFieldKind.radio,
        label: field.label,
        value: toggle ? null : shown,
        child: GestureDetector(
          key: ValueKey('field-${field.name}-$index'),
          behavior: HitTestBehavior.opaque,
          onTap: _busy ? null : () => unawaited(_fill(field, place)),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: changed ? Colors.white : const Color(0x22047283),
              border: Border.all(color: const Color(0xFF047283)),
            ),
            child: !changed
                ? null
                : ExcludeSemantics(
                    child: toggle
                        ? on
                              ? FittedBox(
                                  child: Icon(
                                    field.kind == FormFieldKind.radio
                                        ? Icons.circle
                                        : Icons.check,
                                    color: Colors.black,
                                  ),
                                )
                              : null
                        : Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 2 * scale,
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: field.multiline
                                  ? (rtl
                                        ? Alignment.topRight
                                        : Alignment.topLeft)
                                  : (rtl
                                        ? Alignment.centerRight
                                        : Alignment.centerLeft),
                              child: Text(
                                shown,
                                textScaler: TextScaler.noScaling,
                                textDirection: rtl
                                    ? TextDirection.rtl
                                    : TextDirection.ltr,
                                style: _pageStyle(
                                  shown,
                                  (field.multiline
                                          ? 11
                                          : (place.box.height * 0.62).clamp(
                                              4.0,
                                              14.0,
                                            )) *
                                      scale,
                                  0,
                                  false,
                                ),
                              ),
                            ),
                          ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _selectedBar(_Item item) {
    final mark = item.mark;
    final resizable = mark is! BlackoutMark;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          if (mark is TextMark)
            TextButton.icon(
              onPressed: _busy ? null : () => _editSelected(item),
              icon: const Icon(Icons.edit_outlined),
              label: Text(s['markSelectedEdit']),
            ),
          if (resizable) ...[
            IconButton(
              tooltip: s['markSelectedSmaller'],
              onPressed: () => _resize(item, 1 / 1.15),
              icon: const Icon(Icons.remove_circle_outline),
            ),
            IconButton(
              tooltip: s['markSelectedBigger'],
              onPressed: () => _resize(item, 1.15),
              icon: const Icon(Icons.add_circle_outline),
            ),
          ],
          if (_pdf!.pages.length > 1)
            TextButton.icon(
              onPressed: () => _copyToAll(item),
              icon: const Icon(Icons.copy_all_outlined),
              label: Text(s['markSelectedCopy']),
            ),
          TextButton.icon(
            key: const ValueKey('mark-delete'),
            onPressed: () => _remove(item.key),
            icon: const Icon(Icons.delete_outline),
            label: Text(s['markSelectedDelete']),
          ),
        ],
      ),
    );
  }

  Widget _pageBar() {
    final count = _pdf!.pages.length;
    if (count < 2) return const SizedBox.shrink();
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: s['previousPage'],
          onPressed: _page > 1 && !_busy ? () => _goTo(_page - 1) : null,
          icon: const Icon(Icons.chevron_left),
        ),
        Text('${s['page']} $_page / $count'),
        IconButton(
          tooltip: s['nextPage'],
          onPressed: _page < count && !_busy ? () => _goTo(_page + 1) : null,
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    );
  }

  Widget _toolbar() {
    Widget tool(
      String id,
      IconData icon,
      String label,
      VoidCallback onPressed, {
      bool on = false,
    }) => Padding(
      padding: const EdgeInsetsDirectional.only(end: 4),
      child: TextButton(
        key: ValueKey('mark-tool-$id'),
        style: TextButton.styleFrom(
          backgroundColor: on
              ? Theme.of(context).colorScheme.secondaryContainer
              : null,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        ),
        onPressed: _busy ? null : onPressed,
        child: Semantics(
          selected: on,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [Icon(icon), const SizedBox(height: 2), Text(s[label])],
          ),
        ),
      ),
    );
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              tool('sign', Icons.draw_outlined, 'markSignature', _addSignature),
              tool('text', Icons.text_fields, 'markText', _addText),
              tool(
                'picture',
                Icons.add_photo_alternate_outlined,
                'markPicture',
                _addPicture,
              ),
              tool(
                'change',
                Icons.edit_note,
                'markChangeText',
                () => _setMode(_Mode.changeText),
                on: _mode == _Mode.changeText,
              ),
              tool(
                'blackout',
                Icons.format_color_fill,
                'markBlackout',
                () => _setMode(_Mode.blackout),
                on: _mode == _Mode.blackout,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Joins pieces of text that sit side by side into lines, so a line can be
/// changed as a whole. Pieces far apart, such as columns, stay separate.
List<PageTextLine> groupLines(List<PageTextLine> pieces) {
  final lines = <PageTextLine>[];
  for (final piece in pieces) {
    final last = lines.lastOrNull;
    if (last != null) {
      final a = last.box, b = piece.box;
      final overlap = math.min(a.bottom, b.bottom) - math.max(a.top, b.top);
      final gap = math.max(a.left, b.left) - math.min(a.right, b.right);
      final tall = math.max(a.height, b.height);
      if (overlap > math.min(a.height, b.height) * 0.5 && gap < tall * 0.9) {
        final left = math.min(a.left, b.left), top = math.min(a.top, b.top);
        final spaced =
            gap < tall * 0.12 ||
            last.text.endsWith(' ') ||
            piece.text.startsWith(' ');
        lines.last = (
          box: PageBox(
            left,
            top,
            math.max(a.right, b.right) - left,
            math.max(a.bottom, b.bottom) - top,
          ),
          text: '${last.text}${spaced ? '' : ' '}${piece.text}',
        );
        continue;
      }
    }
    lines.add(piece);
  }
  return lines;
}
